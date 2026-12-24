// The transcript view's page. Swift calls omux.setTheme and omux.render; the page posts
// {type: 'open', href}, {type: 'copy', text}, {type: 'changes'}, {type: 'path', path},
// {type: 'agent', id}, {type: 'send', text}, {type: 'quote', text}, {type: 'manage', command}
// and {type: 'config', ...} through the omux handler. render() gets `blocks` as null when the
// conversation didn't change, else {full, total, blocks}: the blocks that changed (or all of
// them), each with a revision. Ids equal positions, so the page keeps them in an array by id.
(function () {
  'use strict';
  const list = document.getElementById('list');
  const cache = new Map();      // block id -> { block, rev, el }
  // What the user opened and where they scrolled, per session: a page shows one session at a
  // time and switches between them, and each should come back as it was left.
  const sessions = new Map();
  let sessionID = null;
  let openRows = new Set();     // tool row ids the user expanded
  let closedRows = new Set();   // rows open by default (errors) the user closed
  let openGroups = new Set();   // tool blocks the user unfolded
  let openThoughts = new Set();
  let fullOutputs = new Set();
  let openForms = new Set();
  let confirming = new Map();   // "blockId:row" -> action awaiting confirmation
  function sessionState(id) {
    let s = sessions.get(id);
    if (!s) { s = { openRows: new Set(), closedRows: new Set(), openGroups: new Set(), openThoughts: new Set(), fullOutputs: new Set(), openForms: new Set(), confirming: new Map(), scrollY: null }; sessions.set(id, s); }
    return s;
  }
  function switchSession(id) {
    if (sessionID !== null) sessionState(sessionID).scrollY = window.scrollY;
    sessionID = id;
    const s = sessionState(id);
    openRows = s.openRows; closedRows = s.closedRows; openGroups = s.openGroups; openThoughts = s.openThoughts;
    fullOutputs = s.fullOutputs; openForms = s.openForms; confirming = s.confirming;
    openTurns = s.openTurns ||= new Set();
    closedTurns = s.closedTurns ||= new Set();
    openSteps = s.openSteps ||= new Set();
    return s;
  }
  let statusEl = null, agents = [], blocksNow = [], unseen = 0, hasGit = false;
  // While the agent works, queued prompts gather under the Working card as "Up next" instead
  // of sitting in the stream; when it isn't working they show as dashed bubbles in place.
  let nestQueued = false;
  // A long conversation is drawn tail first: the newest blocks now, the rest in idle time above them.
  let pendingBuild = [];   // ids not built yet, ascending
  const pendingSet = new Set();
  let buildTimer = null;
  const eagerCount = 60, chunkSize = 80;
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const easeOut = 'cubic-bezier(.2,.75,.25,1)';

  // The scroll position and card edges use the final layout from the first frame.
  // Only reveal the added lines. A token on the same line needs no animation.
  const streamSizes = new Map();
  const growth = new ResizeObserver(entries => {
    for (const {target, contentRect: size} of entries) {
      if (!streamSizes.has(target)) continue;
      const before = streamSizes.get(target);
      streamSizes.set(target, size);
      if (reducedMotion.matches || !before?.height || before.width !== size.width || size.height <= before.height) continue;
      const delta = Math.min(96, size.height - before.height);
      target.animate({clipPath: [`inset(0 0 ${delta}px 0)`, 'inset(0 0 0px 0)']},
        {duration: 155, easing: easeOut});
    }
  });
  function watchStream(nodes) {
    for (const target of streamSizes.keys()) {
      if (!nodes.includes(target)) { growth.unobserve(target); streamSizes.delete(target); }
    }
    for (const target of nodes) {
      if (target && !streamSizes.has(target)) { streamSizes.set(target, null); growth.observe(target); }
    }
  }

  // Animate only what is on screen after placement. All parts of a turn fade
  // together, newest first. Prepending old history never triggers this again.
  function revealSession() {
    if (reducedMotion.matches) return;
    let delay = 0;
    for (let node = list.lastElementChild; node; node = node.previousElementSibling) {
      const rect = node.getBoundingClientRect();
      if (!rect.height || rect.top >= innerHeight) continue;
      if (rect.bottom <= 0) break;
      node.animate({opacity: [0.35, 1]}, {duration: 190, delay, easing: easeOut, fill: 'backwards'});
      if (node.classList.contains('user')) delay = Math.min(54, delay + 18);
    }
  }

  function post(message) {
    try { window.webkit.messageHandlers.omux.postMessage(message); } catch (e) {}
  }
  function esc(s) {
    return String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  }
  function el(html) {
    const t = document.createElement('template');
    t.innerHTML = html.trim();
    return t.content.firstElementChild;
  }
  function nearBottom() {
    return window.innerHeight + window.scrollY >= document.body.scrollHeight - 120;
  }
  // Until when a smooth scroll to the end may still be under way: the end is not reached yet
  // then, and the view belongs there all the same.
  let gliding = 0;
  function toBottom(smooth) {
    gliding = smooth ? performance.now() + 600 : 0;
    if (smooth && !reducedMotion.matches && document.body.scrollHeight - (window.innerHeight + window.scrollY) < 1200) {
      window.scrollTo({ top: document.body.scrollHeight, behavior: 'smooth' });
    } else {
      window.scrollTo(0, document.body.scrollHeight);
    }
  }

  // Pictures reach the page as data URLs omux made itself. The string lands in an attribute,
  // and a record holds whatever its writer put there (a tool's result, a transcript copied
  // from another machine), so anything that isn't exactly such a URL isn't drawn.
  const pictureURL = /^data:image\/(?:png|jpeg|gif|webp);base64,[A-Za-z0-9+/]+={0,2}$/;
  function pictureHTML(src, cls, alt) {
    return pictureURL.test(src) ? `<img class="${cls}" src="${esc(src)}" alt="${esc(alt)}">` : '';
  }

  // MARK: Markdown. No raw HTML from the model, highlighted code, links opened by the app.
  const renderer = {
    html(token) { return esc(token.text || token.raw || ''); },
    // The alt text is the model's, and marked hands it over as written: a quote in it ended
    // the attribute, and what followed was markup. Nothing loads from the network here either
    // (see the page's policy), so a picture that isn't inline shows as a link to it.
    image(token) {
      const href = token.href || '', alt = esc(token.text || '');
      if (pictureURL.test(href)) return `<img src="${esc(href)}" alt="${alt}">`;
      return `<a href="${esc(href)}">${alt || esc(href)}</a>`;
    },
    code(token) {
      const lang = (token.lang || '').trim().split(/\s+/)[0];
      let body;
      if (lang && hljs.getLanguage(lang)) body = hljs.highlight(token.text, { language: lang }).value;
      else body = esc(token.text);
      return `<pre><button class="copy" type="button">Copy</button><code class="hljs${lang ? ' language-' + esc(lang) : ''}">${body}</code></pre>`;
    },
    link(token) {
      const text = this.parser.parseInline(token.tokens);
      return `<a href="${esc(token.href)}" title="${esc(token.title || '')}">${text}</a>`;
    }
  };
  marked.use({ renderer, gfm: true, breaks: false });

  // What a reply may be made of once marked is done with it: structure, emphasis, code and
  // links. The renderer above already escapes what the model wrote as markup; this is the
  // second lock, so that a way past it leaves text on the page and not an element. An element
  // could carry the attributes this page's own clicks listen for (data-manage, a form of
  // class info-form), cover the page with a style, and so act as the user on the next click.
  const replyTags = {
    P: [], BR: [], HR: [], EM: [], STRONG: [], DEL: [], BLOCKQUOTE: [], UL: [], OL: ['start'], LI: [],
    H1: [], H2: [], H3: [], H4: [], H5: [], H6: [], TABLE: [], THEAD: [], TBODY: [], TR: [], TH: ['align'], TD: ['align'],
    PRE: [], CODE: ['class'], SPAN: ['class'], A: ['href', 'title'], IMG: ['src', 'alt'],
    INPUT: ['type', 'checked', 'disabled'], BUTTON: ['class', 'type']
  };
  // The classes highlight.js writes: hljs-keyword, language-xml, function_.
  const codeClass = /^(?:hljs[\w-]*|language-[\w+#.-]+|\w+_)$/;

  // Markdown destinations are URLs. Only the local path goes to the session's
  // previewer, never a file: navigation in WebKit or an external app launch.
  function previewPath(href) {
    let path = href.split(/[?#]/, 1)[0];
    if (/^file:/i.test(path)) {
      const local = /^file:(?:\/\/(?:localhost)?)?(\/(?!\/).+)$/i.exec(path);
      if (!local) return null;
      path = local[1];
    }
    try { path = decodeURIComponent(path); } catch { return null; }
    if (!path || path.startsWith('//') || /[\\\x00-\x1f\x7f]/.test(path) || /^[^/]*:/.test(path)) return null;
    return path.replace(/:\d+(?::\d+)?$/, '');
  }

  function sanitize(html) {
    // A template's content is inert: nothing in it loads or runs while it is looked over.
    const t = document.createElement('template');
    t.innerHTML = html;
    const comments = document.createTreeWalker(t.content, NodeFilter.SHOW_COMMENT);
    for (let c = comments.nextNode(), next; c; c = next) { next = comments.nextNode(); c.remove(); }
    for (const node of Array.from(t.content.querySelectorAll('*'))) {
      // Gone with an element above it.
      if (!t.content.contains(node)) continue;
      // The name is the reply's to choose, so only the list's own entries count for it.
      const tag = node.tagName, allowed = Object.hasOwn(replyTags, tag) ? replyTags[tag] : null;
      // Of these three only what the renderer itself writes: an inline picture, a task's
      // checkbox, a code block's Copy button.
      const known = allowed
        && (tag !== 'IMG' || pictureURL.test(node.getAttribute('src') || ''))
        && (tag !== 'INPUT' || node.getAttribute('type') === 'checkbox')
        && (tag !== 'BUTTON' || (node.className === 'copy' && node.getAttribute('type') === 'button'));
      if (!known) { node.replaceWith(document.createTextNode(node.textContent)); continue; }
      for (const name of node.getAttributeNames()) {
        const value = node.getAttribute(name);
        const keep = allowed.includes(name)
          && (name !== 'class' || tag === 'BUTTON' || value.split(/\s+/).filter(Boolean).every(c => codeClass.test(c)));
        if (!keep) node.removeAttribute(name);
      }
      if (tag === 'A') {
        const href = node.getAttribute('href') || '';
        if (!/^(?:https?:|mailto:)/i.test(href)) {
          const path = previewPath(href);
          if (!path) { node.replaceWith(...node.childNodes); continue; }
          // Keep a keyboard-accessible link, with no navigable local URL.
          node.setAttribute('href', '#');
          node.dataset.path = path;
          if (!node.title) node.title = path;
        }
      }
      if (tag === 'INPUT') node.setAttribute('disabled', '');
    }
    return t.innerHTML;
  }

  function markdown(text) {
    try { return sanitize(marked.parse(text)); } catch (e) { return `<p>${esc(text)}</p>`; }
  }

  // Paths like src/app/layout.tsx or ./build.sh:12 become links that open the file preview.
  const pathPattern = /(?<![\w@/.-])((?:\.{1,2}\/|~\/|\/)?(?:[\w.-]+\/)+[\w.-]+\.[A-Za-z0-9]{1,8})(:\d+)?(?![\w/])/g;
  // A note with a link in it, like /remote-control's, gets the link; the rest is plain text.
  function noteHTML(text) {
    return esc(text).replace(/https?:\/\/[^\s<]+/g, (url) => `<a href="${url}">${url}</a>`);
  }

  function linkifyPaths(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const p = node.parentElement;
        if (!p || p.closest('a, pre, .path')) return NodeFilter.FILTER_REJECT;
        // A global regexp's test() would resume at the previous text node's match.
        return node.nodeValue.search(pathPattern) >= 0 ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
      }
    });
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    for (const node of nodes) {
      const frag = document.createDocumentFragment();
      let last = 0;
      const text = node.nodeValue;
      pathPattern.lastIndex = 0;
      let m;
      while ((m = pathPattern.exec(text))) {
        frag.appendChild(document.createTextNode(text.slice(last, m.index)));
        const a = document.createElement('span');
        a.className = 'path';
        a.dataset.path = m[1];
        a.textContent = m[0];
        frag.appendChild(a);
        last = m.index + m[0].length;
      }
      frag.appendChild(document.createTextNode(text.slice(last)));
      node.replaceWith(frag);
    }
  }

  function timeOf(ms) {
    if (!ms) return '';
    return new Date(ms).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  }
  function duration(seconds) {
    const s = Math.round(Math.max(0, seconds));
    if (s < 60) return s + 's';
    if (s < 3600) return Math.floor(s / 60) + 'm ' + (s % 60) + 's';
    return Math.floor(s / 3600) + 'h ' + String(Math.floor(s % 3600 / 60)).padStart(2, '0') + 'm';
  }
  function tokens(n) { return n >= 1000 ? (n / 1000).toFixed(1) + 'k' : String(n); }
  function shortModel(id) {
    const parts = String(id).split('-');
    const name = parts.slice(1).find(p => !/^\d+$/.test(p)) || parts[1] || id;
    const nums = parts.filter(p => /^\d+$/.test(p)).slice(0, 2).join('.');
    return name.charAt(0).toUpperCase() + name.slice(1) + (nums ? ' ' + nums : '');
  }

  // MARK: Diffs. Lines in common stay grey; removed lines red, added green.
  function lineDiff(oldText, newText) {
    const a = oldText == null ? [] : oldText.split('\n');
    const b = newText == null ? [] : newText.split('\n');
    if (a.length * b.length > 250000) {
      return a.map(l => ['d', l]).concat(b.map(l => ['a', l]));
    }
    const n = a.length, m = b.length;
    const dp = new Array((n + 1) * (m + 1)).fill(0);
    for (let i = n - 1; i >= 0; i--)
      for (let j = m - 1; j >= 0; j--)
        dp[i * (m + 1) + j] = a[i] === b[j] ? dp[(i + 1) * (m + 1) + j + 1] + 1 : Math.max(dp[(i + 1) * (m + 1) + j], dp[i * (m + 1) + j + 1]);
    const out = [];
    let i = 0, j = 0;
    while (i < n && j < m) {
      if (a[i] === b[j]) { out.push(['=', a[i]]); i++; j++; }
      else if (dp[(i + 1) * (m + 1) + j] >= dp[i * (m + 1) + j + 1]) { out.push(['d', a[i]]); i++; }
      else { out.push(['a', b[j]]); j++; }
    }
    while (i < n) out.push(['d', a[i++]]);
    while (j < m) out.push(['a', b[j++]]);
    return out;
  }
  function diffHTML(row) {
    let lines;
    if (row.unified != null) {
      lines = row.unified.split('\n').map(l => {
        if (l.startsWith('+++') || l.startsWith('---') || l.startsWith('diff ') || l.startsWith('index ')) return ['h', l];
        if (l.startsWith('@@')) return ['h', l];
        if (l.startsWith('+')) return ['a', l.slice(1)];
        if (l.startsWith('-')) return ['d', l.slice(1)];
        return ['=', l.replace(/^ /, '')];
      });
    } else {
      lines = lineDiff(row.old, row.new);
    }
    const cap = 160;
    let html = '';
    lines.slice(0, cap).forEach(([k, l]) => {
      const mark = k === 'a' ? '+' : k === 'd' ? '−' : ' ';
      html += `<div class="${k === 'a' ? 'a' : k === 'd' ? 'd' : k === 'h' ? 'h' : 'c'}"><span class="mark">${mark}</span>${esc(l)}</div>`;
    });
    if (lines.length > cap) html += `<div class="more">${lines.length - cap} more lines</div>`;
    return `<div class="diff">${html}</div>`;
  }
  function diffCounts(row) {
    if (row.unified != null) {
      const ls = row.unified.split('\n');
      return [ls.filter(l => l.startsWith('+') && !l.startsWith('+++')).length, ls.filter(l => l.startsWith('-') && !l.startsWith('---')).length];
    }
    return [row.new == null ? 0 : row.new.split('\n').length, row.old == null ? 0 : row.old.split('\n').length];
  }

  // MARK: Tool rows
  const editTools = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'edit']);
  const readTools = new Set(['Read', 'Grep', 'Glob', 'LS', 'Search', 'WebFetch', 'WebSearch']);
  function tagClass(name) {
    if (editTools.has(name)) return 'edit';
    if (name === 'Bash' || name === 'Shell') return 'bash';
    if (readTools.has(name)) return 'read';
    if (name === 'Task' || name === 'Agent') return 'task';
    return 'other';
  }
  function agentFor(row, remaining) {
    if (row.name !== 'Task' && row.name !== 'Agent') return null;
    return agents.find(a => !a.codex && !a.gemini && (!remaining || remaining.has(a.id)) &&
      (a.description === row.detail || (row.detail?.endsWith('…') && a.description.startsWith(row.detail.slice(0,-1))))) || null;
  }
  function rowOpen(row) {
    if (openRows.has(row.id)) return true;
    return row.isError && !!row.output && !closedRows.has(row.id);
  }

  function outputHTML(row) {
    const text = row.output || '';
    let body;
    if (text.length > 5000 && !fullOutputs.has(row.id)) {
      const hidden = text.length - 4500;
      body = esc(text.slice(0, 3000)) + `\n<span class="more-output" data-more="${esc(row.id)}">… ${hidden.toLocaleString()} characters hidden · show all</span>\n` + esc(text.slice(-1500));
    } else {
      body = esc(text);
    }
    const pictures = (row.images || []).map(src => pictureHTML(src, 'result-image', 'image from ' + row.name)).join('');
    return `<div class="output${row.isError ? ' error' : ''}">${pictures ? `<div class="result-images">${pictures}</div>` : ''}${body}</div>`;
  }

  function toolRowHTML(row, block) {
    const tag = tagClass(row.name);
    const question = row.name === 'AskUserQuestion' || row.name === 'request_user_input';
    // A failed or declined edit can still contain its proposed diff. Show the
    // reason it was declined and keep it out of the changed-file count.
    const hasDiff = !row.isError && (row.old != null || row.new != null || row.unified != null);
    const hasOutput = !!row.output || (row.images || []).length > 0;
    const expandable = !row.trimmed && ((hasDiff && row.name !== 'ExitPlanMode') || hasOutput);
    const open = expandable && rowOpen(row);
    const agent = agentFor(row);
    let meta;
    if (agent && !agent.finished) {
      meta = `<span class="running agent" data-agent="${esc(agent.id)}"><span class="${agent.blocked ? 'dot pulse amber' : 'spin'}"></span>${esc(agent.activity)} · ${esc(agent.elapsed)}</span>`;
    } else if (agent) {
      meta = `<span class="meta agent" data-agent="${esc(agent.id)}">done · ${esc(agent.elapsed)} ↗</span>`;
    } else if (question && row.running) {
      meta = '';
    } else if (row.running) {
      meta = `<span class="running"><span class="spin"></span>Running</span>`;
    } else if (row.trimmed) {
      meta = `<span class="meta${row.isError ? ' error' : ''}" title="Older output was dropped to save memory; the terminal keeps it">${esc(row.result || 'Done')}</span>`;
    } else if (hasDiff && row.name !== 'ExitPlanMode') {
      const [add, del] = diffCounts(row);
      meta = `<span class="meta">${row.line ? `<span class="line">L${row.line}</span>` : ''}<span class="add">+${add}</span><span class="del">−${del}</span></span>` +
             (block.claude && hasGit ? `<span class="changes" data-changes>Changes ↗</span>`
              : row.path ? `<span class="changes" data-open-path="${esc(row.path)}">Open ↗</span>` : '');
    } else {
      meta = `<span class="meta${row.isError ? ' error' : ''}">${esc(row.result || 'Done')}</span>`;
    }
    const chev = expandable ? `<span class="chev">${open ? '▴' : '▾'}</span>` : '';
    const topics = question && (row.questions || []).map(q => q.header || q.text).filter(Boolean).join(' · ');
    const detail = question ? topics || 'Input requested' : row.name === 'Task' && agent ? row.detail : row.detail || row.name;
    const title = row.path ? ` title="${esc(row.path)}"` : '';
    let html = `<div class="tool${expandable ? ' expandable' : ''}${row.isError ? ' failed' : ''}" data-row="${esc(row.id)}">` +
      `<span class="tag ${tag}">${esc(question ? 'Ask' : row.name)}</span>` +
      `<span class="detail"${title}><span>${esc(detail)}</span></span>${meta}${chev}</div>`;
    if (open && hasDiff && row.name !== 'ExitPlanMode') html += diffHTML(row);
    else if (open && hasOutput) html += outputHTML(row);
    return html;
  }

  function toolsHTML(block) {
    const rows = block.tools || [];
    const folded = rows.length > 6 && !openGroups.has(block.id);
    let html = '';
    if (folded) {
      const hidden = rows.length - 3;
      html += `<div class="fold" data-fold>▸ ${hidden} earlier tool call${hidden === 1 ? '' : 's'}</div>`;
      rows.slice(-3).forEach(r => { html += toolRowHTML(r, block); });
    } else {
      if (rows.length > 6) html += `<div class="fold" data-fold>▾ ${rows.length} tool calls</div>`;
      rows.forEach(r => { html += toolRowHTML(r, block); });
    }
    return `<div class="tools" data-block="${block.id}">${html}</div>`;
  }

  function todosHTML(block) {
    const items = block.todos || [];
    const done = items.filter(t => t.status === 'completed').length;
    let html = `<div class="todos-head"><span>Tasks</span><span class="count">${done}/${items.length}</span></div>`;
    for (const t of items) {
      const s = t.status === 'completed' ? 'done' : t.status === 'in_progress' ? 'doing' : 'todo';
      const mark = s === 'done' ? '✓' : s === 'doing' ? '<span class="spin small"></span>' : '';
      html += `<div class="todo ${s}"><span class="box">${mark}</span><span>${esc(t.text)}</span></div>`;
    }
    return `<div class="todos">${html}</div>`;
  }

  function assistantHTML(block) {
    let foot = '';
    if (block.model || block.tokensOut != null) {
      const bits = [];
      if (block.model) bits.push(esc(shortModel(block.model)));
      if (block.tokensIn != null) bits.push('ctx ' + tokens(block.tokensIn));
      if (block.tokensOut != null) bits.push('out ' + tokens(block.tokensOut));
      foot = `<div class="foot"><span>${bits.join(' · ')}</span><span class="actions"><button type="button" data-act="copy">Copy</button></span></div>`;
    } else {
      foot = `<div class="foot"><span></span><span class="actions"><button type="button" data-act="copy">Copy</button></span></div>`;
    }
    return `<div class="assistant"><div class="body">${markdown(block.text)}</div>${foot}</div>`;
  }

  // Queued by Claude Code ("queued"), or sent and not yet confirmed as queued ("queuing").
  function isQueued(b) { return b && b.kind === 'user' && (b.pending === 'queued' || b.pending === 'queuing'); }
  // Claude Code reads its queue between tool calls, so a long tool call is what a queued prompt
  // waits on; Codex only takes its queue once the turn ends.
  let queueReadsMidTurn = false;
  // Keep the controls in the header. Their footprint stays fixed when the time fades out.
  const promptActions = `<div class="actions" role="group" aria-label="Prompt actions">
    <button type="button" data-act="copy" title="Copy prompt" aria-label="Copy prompt"><svg viewBox="0 0 20 20"><rect x="7" y="7" width="10" height="10" rx="2"/><path d="M12 4V3a1 1 0 0 0-1-1H4a2 2 0 0 0-2 2v7a1 1 0 0 0 1 1h1"/></svg><svg class="check" viewBox="0 0 20 20"><path d="m3 10 4 4L17 4"/></svg></button>
    <button type="button" data-act="quote" title="Quote in draft" aria-label="Quote in draft"><svg viewBox="0 0 20 20"><path d="M3 9h5v6H3v-4c0-3 1-5 4-6M12 9h5v6h-5v-4c0-3 1-5 4-6"/></svg></button>
    <button type="button" data-act="resend" title="Send again" aria-label="Send again"><svg viewBox="0 0 20 20"><path d="m2.5 3 15 7-15 7 2-7-2-7Zm2 7h7"/></svg></button>
    <button type="button" class="reuse-turn" data-act="reuse" title="Reuse prompt in draft" aria-label="Reuse prompt in draft"><svg viewBox="0 0 20 20"><path d="M8 4 3 9l5 5M4 9h8q5 0 5 5v2"/></svg></button>
  </div>`;
  function queueHint() { return queueReadsMidTurn ? 'read once the running tool call returns' : 'sent when the turn ends'; }
  function userHTML(block) {
    if (block.pending === 'removed' || (isQueued(block) && nestQueued)) return `<div class="queued-slot" hidden></div>`;
    const images = (block.images || []).map(src => pictureHTML(src, 'thumb', 'pasted image')).join('');
    // A prompt just sent looks like any other prompt; its record replaces it in place when it lands.
    const state = isQueued(block) ? `<div class="pending queued"><span class="dot pulse"></span>Queued · ${queueHint()}</div>` : '';
    return `<div class="user${block.pending && block.pending !== 'sent' ? ' is-pending' : ''}">` +
      `${images ? `<div class="thumbs">${images}</div>` : ''}` +
      `<div class="bubble">${esc(block.text)}</div>${state}<div class="prompt-tools">` +
      `${!state && block.time ? `<div class="time">${timeOf(block.time)}</div>` : ''}${promptActions}</div></div>`;
  }

  // A sent prompt and its saved record share a header. Preserve the bubble,
  // focus and controls when the provider fills in the timestamp or attachments.
  function patchPrompt(head, next) {
    const bubble = head.querySelector('.bubble');
    const text = next.querySelector('.bubble').textContent;
    if (bubble.textContent !== text) bubble.textContent = text;
    for (const name of ['thumbs', 'time']) {
      const old = head.querySelector('.' + name), fresh = next.querySelector('.' + name);
      if (old && fresh && old.isEqualNode(fresh)) continue;
      old?.remove();
      if (fresh) (name === 'thumbs' ? head : head.querySelector('.prompt-tools')).prepend(fresh);
    }
    return head;
  }

  function thinkingHTML(block, label) {
    const open = openThoughts.has(block.id);
    const words = block.text.split(/\s+/).length;
    return `<div class="thinking${open ? ' open' : ''}" data-think="${block.id}"><div class="head">${open ? '▾' : '▸'} ${label || 'Thinking'} <span class="count">${words} words</span></div>${open ? `<div class="body">${markdown(block.text)}</div>` : ''}</div>`;
  }

  const actionLabels = { login: 'Sign in', logout: 'Sign out', reconnect: 'Reconnect', remove: 'Remove', enable: 'Enable', disable: 'Disable', uninstall: 'Uninstall' };
  function infoHTML(block) {
    const info = block.info || {};
    const rows = (info.rows || []).map((r, i) => {
      const dot = r.state ? `<span class="dot ${r.state === 'on' ? 'on' : r.state === 'off' ? 'off' : 'ask'}"></span>` : '<span class="dot none"></span>';
      const key = `${block.id}:${i}`;
      const pending = confirming.get(key);
      let actions = '';
      if (pending) {
        actions = `<span class="row-actions confirm">${esc(actionLabels[pending] || pending)}? <button type="button" data-confirm="yes">Yes</button><button type="button" data-confirm="no">No</button></span>`;
      } else if ((r.actions || []).length) {
        actions = `<span class="row-actions">${r.actions.map(a => `<button type="button" data-action="${esc(a)}">${esc(actionLabels[a] || a)}</button>`).join('')}</span>`;
      }
      return `<div class="info-row${actions ? ' has-actions' : ''}" data-i="${i}">${dot}<span class="name">${esc(r.name)}</span><span class="detail" title="${esc(r.detail)}">${esc(r.detail)}</span><span class="note">${esc(r.note)}</span>${actions}</div>`;
    }).join('');
    let form = '';
    if (info.form && openForms.has(block.id)) {
      if (['mcp', 'codex-mcp', 'gemini-mcp'].includes(info.form)) {
        const gemini = info.form === 'gemini-mcp';
        const codex = info.form === 'codex-mcp';
        form = `<form class="info-form" data-form="mcp-add">` +
          `<input name="name" placeholder="name" required pattern="[\\w.-]{1,64}">` +
          `<select name="transport"><option value="stdio">stdio</option><option value="http">http</option>${codex ? '' : '<option value="sse">sse</option>'}</select>` +
          `<input name="target" placeholder="command and args, or URL" required class="wide">` +
          `<select name="scope"><option value="user">user</option>${codex ? '' : gemini ? '<option value="project">.gemini/settings.json</option>' : '<option value="local">this project, local</option><option value="project">.mcp.json, shared</option>'}</select>` +
          `<button type="submit">Add</button><button type="button" data-cancel>Cancel</button></form>`;
      } else if (info.form === 'permission') {
        form = `<form class="info-form" data-form="perm-add">` +
          `<select name="kind"><option value="allow">allow</option><option value="deny">deny</option><option value="ask">ask</option></select>` +
          `<input name="rule" placeholder="Bash(npm test:*), Read, WebFetch(domain:example.com)" required class="wide">` +
          `<select name="scope"><option value="user">user</option><option value="project">project</option><option value="local">project, local</option></select>` +
          `<button type="submit">Add</button><button type="button" data-cancel>Cancel</button></form>`;
      }
    }
    const addButton = info.form && !openForms.has(block.id) ? `<button type="button" class="manage" data-add>Add…</button>` : '';
    const extra = info.actionID ? `<button type="button" class="manage" data-info-action="${esc(info.actionID)}">${esc(info.actionLabel || info.actionID)}</button>` : '';
    return `<div class="info" data-info="${block.id}"><div class="info-head"><span class="title">${esc(info.title || '')}</span><span class="summary">${esc(info.summary || '')}</span>${addButton}` +
      `${extra}${info.command ? `<button type="button" class="manage" data-manage="${esc(info.command)}">Manage in terminal ↗</button>` : ''}</div>${form}` +
      `<div class="info-rows">${rows || `<div class="info-empty">${esc(info.empty || 'Nothing configured.')}</div>`}</div></div>`;
  }

  function infoRow(target) {
    const box = target.closest('[data-info]');
    const rowEl = target.closest('.info-row');
    if (!box || !rowEl) return null;
    const blockId = Number(box.dataset.info);
    const entry = cache.get(blockId);
    if (!entry) return null;
    const block = entry.block;
    const i = Number(rowEl.dataset.i);
    return { blockId, block, i, row: (block.info.rows || [])[i] };
  }
  list.addEventListener('submit', e => {
    const form = e.target.closest('form.info-form');
    if (!form) return;
    e.preventDefault();
    const box = form.closest('[data-info]');
    const blockId = Number(box.dataset.info);
    const fields = {};
    new FormData(form).forEach((v, k) => { fields[k] = String(v); });
    post({ type: 'config', action: form.dataset.form, block: blockId, fields });
    openForms.delete(blockId);
    rerender(blockId);
  });

  function blockHTML(block) {
    switch (block.kind) {
      case 'info': return infoHTML(block);
      case 'user': return userHTML(block);
      case 'assistant': return assistantHTML(block);
      case 'thinking': return thinkingHTML(block);
      case 'summary': return thinkingHTML(block, 'Context summary');
      case 'tools': return toolsHTML(block);
      case 'todos': return todosHTML(block);
      case 'note': return `<div class="note">${noteHTML(block.text)}</div>`;
    }
    return '';
  }

  function build(block) {
    const node = el(blockHTML(block) || '<div></div>');
    node.dataset.id = block.id;
    if (block.kind === 'assistant' || block.kind === 'thinking' || block.kind === 'summary') linkifyPaths(node);
    return node;
  }

  // The queue is a strip along the bottom of the chat, so it never narrows the reply.
  // Each item can move up or down or be removed; omux re-queues them in the new order.
  const queuePanel = el(`<aside class="queue-panel" aria-label="Queued prompts"></aside>`);
  document.body.appendChild(queuePanel);
  function renderQueue(queued, editable) {
    const show = queued.length > 0;
    queuePanel.classList.toggle('show', show);
    document.body.classList.toggle('has-queue', show);
    const main = document.querySelector('main');
    if (!show) { if (queuePanel.innerHTML) { queuePanel.innerHTML = ''; main.style.paddingBottom = ''; } return; }
    const items = queued.map((b, i) => `<li data-qid="${b.id}">` +
      `<span class="n">${i + 1}</span>` +
      `<div class="qtext" title="${esc(b.text)}">${esc(b.text.length > 300 ? b.text.slice(0, 300) + '…' : b.text)}</div>` +
      (editable && b.pending === 'queued' ? `<div class="qactions">` +
      `<button type="button" data-q="up" ${i === 0 ? 'disabled' : ''} title="Earlier">↑</button>` +
      `<button type="button" data-q="down" ${i === queued.length - 1 ? 'disabled' : ''} title="Later">↓</button>` +
      `<button type="button" data-q="remove" title="Remove">✕</button></div>` : '') + `</li>`).join('');
    const now = editable && queued.some(b => b.pending === 'queued') ? `<button type="button" class="qnow" data-q="now" data-qid="${queued[0].id}" title="Interrupt the turn and send the queue now (⌃X ⌃S)">Send now</button>` : '';
    const html = `<div class="queue-title"><span class="dot pulse"></span>Up next · ${queued.length}<span class="hint">${queueHint()}, in order</span>${now}</div><ol>${items}</ol>`;
    if (html === queuePanel.innerHTML) return;
    queuePanel.innerHTML = html;
    // Room under the chat so the last lines can scroll above the box.
    main.style.paddingBottom = (queuePanel.offsetHeight + 4) + 'px';
  }
  queuePanel.addEventListener('click', e => {
    const b = e.target.closest('[data-q]');
    if (!b || b.disabled) return;
    post({ type: 'queue', action: b.dataset.q, id: Number(b.closest('[data-qid]').dataset.qid) });
  });

  function statusHTML(s) {
    if (!s) return '';
    switch (s.state) {
      case 'sent':
      case 'working': {
        // "Thinking" until the first tool call of the turn; then "Working". Dots grow and reset.
        const last = blocksNow.length ? blocksNow[blocksNow.length - 1] : null;
        const verb = s.state === 'sent' ? 'Sent' : s.sending ? 'Sending' : last?.kind === 'user' ? 'Thinking' : 'Working';
        return `<div class="status ${s.state}"><span class="dot pulse"></span><div class="grow"><div class="title"><span>${verb}<span class="dots" aria-hidden="true"><i>.</i><i>.</i><i>.</i></span></span><span class="elapsed" data-since="${s.since || ''}"></span></div>${s.detail ? `<div class="detail">${esc(s.detail)}</div>` : ''}${s.live ? `<div class="live">${markdown(s.live)}<span class="caret"></span></div>` : ''}</div></div>`;
      }
      case 'done': {
        const worked = s.workedFor ? `<span class="worked">· worked for ${esc(s.workedFor)}</span>` : '';
        // The reply read off the screen, until its record arrives and takes its place.
        if (s.live) return `<div class="status done"><span class="dot" style="background: var(--green); margin-top: 5px"></span><div class="grow"><div class="title"><span>Done</span>${worked}</div><div class="live">${markdown(s.live)}</div></div></div>`;
        return `<div class="status done"><span class="dot" style="background: var(--green)"></span><span>Done</span>${worked}</div>`;
      }
      case 'blocked':
        return `<div class="status blocked"><span class="dot pulse" style="background: var(--amber)"></span><span>${esc(s.detail ? 'Needs you · ' + s.detail : 'Waiting for your answer')}</span></div>`;
      case 'error':
        return `<div class="status error"><span class="dot" style="background: var(--red)"></span><span>${esc(s.detail ? 'Error · ' + s.detail : 'Error')}</span></div>`;
      case 'interrupted':
        return '<div class="status interrupted"><span class="dot"></span><span>Interrupted</span></div>';
      case 'stopped':
        return `<div class="status stopped">Stopped · send a message to start it again</div>`;
    }
    return '';
  }

  // Updates a status card to match `next` without replacing it; false when they differ in kind.
  function patchStatus(cur, next) {
    // decorateTurns adds layout classes to the live node.
    if (!cur.classList.contains(next.classList[1])) {
      if (!cur.matches('.working,.sent') || !next.matches('.working,.sent')) return false;
      cur.classList.replace(cur.classList.contains('sent') ? 'sent' : 'working', next.classList[1]);
    }
    const a = cur.querySelector(':scope > .grow'), b = next.querySelector(':scope > .grow');
    if (!a || !b) return false;
    const at = a.querySelector(':scope > .title'), bt = b.querySelector(':scope > .title');
    if (!at || !bt || at.children.length !== bt.children.length) return false;
    for (let i = 0; i < bt.children.length; i++) {
      const x = at.children[i], y = bt.children[i];
      if (x.className !== y.className) return false;
      if (y.classList.contains('elapsed')) {
        x.dataset.since = y.dataset.since;
        if (!y.dataset.since) x.textContent = '';
        continue;
      }
      // Sending → Thinking → Working changes one word. Keep the animated dots in phase.
      if (x.firstChild?.nodeType === Node.TEXT_NODE && y.firstChild?.nodeType === Node.TEXT_NODE) {
        if (x.firstChild.data !== y.firstChild.data) x.firstChild.data = y.firstChild.data;
      } else if (x.textContent !== y.textContent) x.replaceWith(y.cloneNode(true));
    }
    for (const cls of ['detail', 'live']) {
      const x = a.querySelector(`:scope > .${cls}`), y = b.querySelector(`:scope > .${cls}`);
      if (x && y) { if (x.innerHTML !== y.innerHTML) x.innerHTML = y.innerHTML; }
      else if (x) x.remove();
      else if (y) { y.classList.add('enter'); if (cls === 'detail') at.after(y); else a.appendChild(y); }
    }
    return true;
  }

  function tick() {
    document.querySelectorAll('.elapsed[data-since]').forEach(e => {
      const since = Number(e.dataset.since);
      if (since) e.textContent = duration((Date.now() - since) / 1000);
    });
  }

  // MARK: Render. Keyed: only blocks whose data changed are rebuilt.
  let summaryEl = null, summaryNow = '', statusNow = '', providerStatus = null;
  // The local echo, its saved record and the agent's status arrive independently.
  // Keep one status row below the prompt until that handoff finishes. This is
  // presentation only: the real provider state still owns the queue and approvals.
  let opening = null;
  function clearOpening() {
    if (opening) clearTimeout(opening.timer);
    opening = null;
  }
  function cardStatus(status, switched) {
    const prompt = blocksNow.at(-1);
    const eligible = cardsOn && prompt?.kind === 'user' && (!prompt.pending || prompt.pending === 'sent');
    if (switched || !eligible || opening?.id !== prompt.id) clearOpening();
    if (!eligible) return status;
    if (status?.state === 'working') {
      clearOpening();
      opening = { id: prompt.id, working: true, since: status.since };
      return status;
    }
    // Never postpone an approval, error, stop or the end of an active turn.
    if (status && (status.state !== 'done' || opening?.working)) {
      clearOpening();
      return status;
    }
    if (prompt.pending === 'sent' && !opening) opening = { id: prompt.id };
    if (!opening) return status;
    // A lingering Done belongs to the previous card. A short idle update can
    // also follow the saved prompt or interrupt the first Working notification.
    if (opening.settled) return { state: 'sent' };
    if (!opening.timer && !prompt.pending) {
      opening.timer = setTimeout(() => {
        // The prompt is saved, but a slow provider hasn't started a reply.
        // Stop the pulse without taking the bottom half of the card away.
        opening.settled = true;
        showStatus({ state: 'sent' }, false);
        decorateTurns();
      }, opening.working ? 350 : 1400);
    }
    return { state: 'working', sending: !opening.working, since: opening.since };
  }

  function showStatus(status, switched) {
    const html = statusHTML(status);
    if (switched || html !== statusNow || (statusEl && statusEl.parentNode !== list)) {
      const next = html ? el(html) : null;
      if (switched || !statusEl || !next || statusEl.parentNode !== list || !patchStatus(statusEl, next)) {
        const fresh = !switched && statusNow !== '' && !!next;
        statusEl?.remove();
        statusEl = next;
        if (next) { if (fresh) next.classList.add('enter'); list.appendChild(next); }
      }
      statusNow = html;
    } else if (statusEl && statusEl !== lastReal()) {
      list.appendChild(statusEl);
    }
  }
  function summaryHTML(s) {
    if (!s) return '';
    const bits = [];
    if (s.started) bits.push('Started ' + timeOf(s.started));
    bits.push(`${s.turns} turn${s.turns === 1 ? '' : 's'}`);
    if (s.files) bits.push(`${s.files} file${s.files === 1 ? '' : 's'} changed`);
    if (s.tokensOut) bits.push(tokens(s.tokensOut) + ' out');
    if (s.branch) bits.push(`<span class="branch">${esc(s.branch)}</span>`);
    return `<div class="summary">${bits.join('<span class="sep">·</span>')}</div>`;
  }

  function render(payload) {
    const switched = payload.session && payload.session !== sessionID;
    const state = switched ? switchSession(payload.session) : null;
    const stick = switched ? false : following();
    if (payload.status) queueReadsMidTurn = !!payload.status.queueEditable;
    const update = payload.blocks;
    const blocksChanged = !!update;
    const changedIds = new Set();
    if (blocksChanged) {
      if (update.full) {
        blocksNow = []; cache.forEach(entry => entry.el.remove()); cache.clear();
        pendingBuild = []; pendingSet.clear(); clearTimeout(buildTimer); buildTimer = null;
      }
      for (const block of update.blocks) { blocksNow[block.id] = block; changedIds.add(block.id); }
      if (update.full && update.blocks.length > eagerCount + 30) {
        for (const block of update.blocks.slice(0, update.blocks.length - eagerCount)) { pendingBuild.push(block.id); pendingSet.add(block.id); changedIds.delete(block.id); }
      }
      if (blocksNow.length > update.total) blocksNow.length = update.total;
      // Gaps can't happen (ids are positions), but a hole would break ordering below.
      for (let i = 0; i < blocksNow.length; i++) if (!blocksNow[i]) blocksNow[i] = { id: i, kind: 'note', text: '', rev: 0 };
    }
    const blocks = blocksNow;
    // Queued prompts nest under the Working card; a change of mode redraws them.
    const nestNow = !!(payload.status && (payload.status.state === 'working' || payload.status.state === 'blocked'));
    if (nestNow !== nestQueued) {
      nestQueued = nestNow;
      for (const b of blocks) if (isQueued(b)) { changedIds.add(b.id); const e = cache.get(b.id); if (e) e.rev = -1; }
    }
    // The first turn count usually lands with the saved record. Give it its
    // space on Enter so it doesn't push a newly opened card down a line.
    const firstSend = cardsOn && !payload.summary && blocks.some(b => b.pending === 'sent');
    const summaryHTMLNow = summaryHTML(payload.summary || (firstSend ? { turns: 1 } : null));
    if (switched || summaryHTMLNow !== summaryNow) {
      summaryNow = summaryHTMLNow;
      if (summaryEl) { summaryEl.remove(); summaryEl = null; }
      if (summaryNow) { summaryEl = el(summaryNow); list.insertBefore(summaryEl, list.firstChild); }
    }
    const agentsJSON = JSON.stringify(payload.agents || []);
    const agentsChanged = agentsJSON !== JSON.stringify(agents);
    agents = payload.agents || [];
    const gitChanged = hasGit !== !!payload.git;
    hasGit = !!payload.git;
    blocksNow = blocks;
    const seen = new Set();
    const stale = blocksChanged || agentsChanged || gitChanged || changedIds.size > 0;
    const noteTop = list.querySelector('.note-top');
    if (!payload.truncated && noteTop) noteTop.remove();
    if (payload.truncated && !noteTop) list.insertBefore(el(`<div class="note note-top">Earlier messages not shown</div>`), summaryEl ? summaryEl.nextSibling : list.firstChild);
    const emptyEl = list.querySelector('.empty');
    const emptyNow = !blocks.length && payload.notice ? payload.notice : '';
    if (emptyEl && emptyEl.dataset.notice !== emptyNow) emptyEl.remove();
    if (emptyNow && (!emptyEl || emptyEl.dataset.notice !== emptyNow)) {
      list.querySelectorAll('[data-id]').forEach(e => e.remove());
      cache.clear();
      list.appendChild(el(`<div class="empty" data-notice="${esc(emptyNow)}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3h11A2.5 2.5 0 0 1 20 5.5v8a2.5 2.5 0 0 1-2.5 2.5H9l-4 4v-4h-.5A2.5 2.5 0 0 1 2 13.5"/></svg><div>${esc(payload.notice)}</div></div>`));
    }
    let added = 0;
    if (stale) {
      for (const block of blocks) {
        seen.add(block.id);
        if (pendingSet.has(block.id)) continue;
        let entry = cache.get(block.id);
        const hasAgent = block.kind === 'tools' && (block.tools || []).some(t => t.name === 'Task' || t.name === 'Agent');
        const redraw = !entry || (changedIds.has(block.id) && entry.rev !== block.rev)
          || (agentsChanged && hasAgent) || (gitChanged && block.kind === 'tools');
        if (redraw) {
          let node = build(block);
          if (entry) {
            // A tool row that just finished gets a brief highlight.
            if (block.kind === 'tools' && entry.block && entry.block.tools) {
              const was = new Set(entry.block.tools.filter(t => t.running).map(t => t.id));
              const had = new Set(entry.block.tools.map(t => t.id));
              for (const t of block.tools) if (!had.has(t.id)) { const el = node.querySelector(`[data-row="${CSS.escape(t.id)}"]`); if (el) el.classList.add('enter'); }
              for (const t of block.tools) if (was.has(t.id) && !t.running) { const el = node.querySelector(`[data-row="${CSS.escape(t.id)}"]`); if (el) el.classList.add('just-done'); }
            }
            if (cardsOn && entry.block.kind === block.kind && block.kind === 'assistant') {
              // Keep the measured body and the copy button stable as text streams.
              const old = entry.el;
              old.querySelector('.body').replaceChildren(...node.querySelector('.body').childNodes);
              if (old.lastElementChild.innerHTML !== node.lastElementChild.innerHTML) old.lastElementChild.replaceWith(node.lastElementChild);
              node = old;
            } else if (cardsOn && block.kind === 'user' && entry.block.kind === 'user' &&
                       !isQueued(block) && !isQueued(entry.block) && !node.hidden && !entry.el.hidden) {
              node = patchPrompt(entry.el, node);
            } else {
              entry.el.replaceWith(node);
            }
          } else {
            if (!update || !update.full) node.classList.add('enter');
            list.insertBefore(node, statusEl); added++;
          }
          entry = { block, rev: block.rev, el: node };
          cache.set(block.id, entry);
        } else if (changedIds.has(block.id)) {
          entry.block = block;
        }
      }
      for (const [id, entry] of cache) {
        if (!seen.has(id)) { entry.el.remove(); cache.delete(id); }
      }
      let prev = list.querySelector('.note-top') || summaryEl;
      for (const block of blocks) {
        const entry = cache.get(block.id);
        if (!entry) continue;
        const node = entry.el;
        // A turn's foot sits between two blocks without being one.
        let after = prev ? prev.nextElementSibling : null;
        while (after && after.classList.contains('turn-foot')) after = after.nextElementSibling;
        if (prev ? after !== node : node.parentNode !== list) list.insertBefore(node, prev ? prev.nextElementSibling : list.firstChild);
        prev = node;
      }
      if (pendingBuild.length && !buildTimer) buildTimer = setTimeout(buildPending, 40);
    }
    // The queue is on the compose box now; the page keeps the prompts out of the stream and draws no panel of its own.
    renderQueue([], queueReadsMidTurn);
    providerStatus = payload.status || null;
    showStatus(cardStatus(providerStatus, switched), switched);
    decorateTurns();
    tick();
    if (blocksChanged) renderOutline(blocks);
    if (blocksChanged && update.full) {
      // Not through requestAnimationFrame: a covered or offscreen page may never get a frame.
      const remembered = state && state.scrollY !== null ? state.scrollY : null;
      const place = () => { if (remembered !== null) window.scrollTo(0, remembered); else toBottom(); };
      place();
      if (switched && blocks.length) revealSession();
      const session = sessionID;
      setTimeout(() => {
        if (session !== sessionID) return;
        place();
        post({ type: 'rendered', session });
      }, 0);
    }
    if (stick) { gliding = performance.now() + 600; requestAnimationFrame(() => toBottom(true)); unseen = 0; }
    else if (added) { unseen += added; }
    updateJump();
    if (finder.open) finder.refresh();
  }

  // Builds the next chunk of older blocks above what's shown, keeping the view where it is.
  function buildPending() {
    buildTimer = null;
    if (!pendingBuild.length) return;
    const ids = pendingBuild.splice(Math.max(0, pendingBuild.length - chunkSize));
    const before = document.body.scrollHeight;
    // Only a view right at the end follows it; one scrolled up even a little keeps its place.
    const wasBottom = window.innerHeight + window.scrollY >= document.body.scrollHeight - 4;
    const first = list.querySelector('[data-id]');
    const frag = document.createDocumentFragment();
    for (const id of ids) {
      pendingSet.delete(id);
      const block = blocksNow[id];
      if (!block) continue;
      const node = build(block);
      cache.set(id, { block, rev: block.rev, el: node });
      frag.appendChild(node);
    }
    list.insertBefore(frag, first || statusEl);
    decorateTurns();
    const grown = document.body.scrollHeight - before;
    // Content was added above: keep the view on what it showed, or at the end if it was there.
    if (wasBottom) toBottom();
    else if (grown > 0) window.scrollTo(0, window.scrollY + grown);
    if (pendingBuild.length) buildTimer = setTimeout(buildPending, 30);
    else { renderOutline(blocksNow); if (finder.open) finder.refresh(); }
  }

  function rerender(blockId) {
    const entry = cache.get(blockId);
    if (!entry) return;
    const node = build(entry.block);
    entry.el.replaceWith(node);
    entry.el = node;
    decorateTurns();
  }

  // MARK: Turn cards. A request and everything up to the next one are drawn as one card: the
  // request is its header, and a foot says what the turn took and changed. The blocks stay
  // flat children of the list, as the rest of this page expects; classes join them up.
  let cardsOn = false;
  let openTurns = new Set(), closedTurns = new Set(), openSteps = new Set();
  let readingMode = '';
  const turnFeet = new Map();   // the request's block id -> its foot
  const turnMarks = ['turn-head', 'turn-mid', 'turn-end', 'turn-live', 'turn-folded', 'turn-worked', 'steps-hidden'];

  // Prefer the runner's final summary. Do not turn a successful shell exit or
  // an assistant's prose into a claim that the tests passed.
  function testResult(row) {
    if (!/^(Bash|Shell|exec_command|Run)$/i.test(row.name) || row.running) return '';
    const output = row.output || row.result || '';
    const suites = output.includes("Test Suite 'All tests'");
    const text = (suites ? output : output.slice(-5000)).replace(/\x1b\[[0-9;]*m/g, '');
    // XCTest repeats each count for nested suites. SwiftPM may also run
    // several test bundles in one command. Only add their top-level results.
    const summary = /Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?/gi;
    const totals = suites
      ? [...text.matchAll(/Test Suite 'All tests' (?:passed|failed).*\r?\n[ \t]*(Executed [^\r\n]+)/gi)].flatMap(m => [...m[1].matchAll(summary)])
      : [...text.matchAll(summary)].slice(-1);
    if (totals.some(m => +m[3]) || /Test Suite 'All tests' failed|\b[1-9]\d* (?:tests? )?failed\b/i.test(text))
      return '<span class="test-fail">Tests failed</span>';
    if (row.isError) return '';
    if (suites && totals.length < (text.match(/Test Suite 'All tests' started/g) || []).length) return '';
    const passed = totals.length ? totals.reduce((n, m) => n + +m[1] - +(m[2] || 0), 0)
      : +(text.match(/\b(\d+) (?:tests? )?passed\b/i) || [])[1];
    return passed > 0 ? `<span class="test-pass">✓ ${passed} test${passed === 1 ? '' : 's'} passed</span>` : '';
  }
  function lastReal() {
    let node = list.lastElementChild;
    while (node && node.classList.contains('turn-foot')) node = node.previousElementSibling;
    return node;
  }
  function baseName(path) { return path.split('/').pop(); }
  function showTurnAgents(head, children) {
    let row = head.lastElementChild?.classList.contains('turn-agents') ? head.lastElementChild : null;
    if (!children.length) { row?.remove(); return; }
    if (!row) { row = el('<div class="turn-agents"></div>'); head.appendChild(row); }
    const html = children.map(agent => {
      const status = agent.blocked ? 'waiting' : agent.finished ? 'finished' : 'running';
      return `<button type="button" data-agent="${esc(agent.id)}" class="${status}" title="Open agent activity">
        <span class="dot"></span><span class="agent-name">${esc(agent.description)}</span>
        <span class="agent-state">${esc(agent.activity)} ↗</span></button>`;
    }).join('');
    if (row.dataset.html !== html) { row.innerHTML = html; row.dataset.html = html; }
  }
  function decorateTurns() {
    requestAnimationFrame(() => queuePin());
    const kids = Array.from(list.children);
    if (!cardsOn) {
      watchStream([]);
      if (!turnFeet.size && !list.querySelector('.turn-head')) return;
      kids.forEach(k => { k.classList.remove(...turnMarks); delete k.dataset.sum; });
      list.querySelectorAll('.turn-agents').forEach(row => row.remove());
      for (const foot of turnFeet.values()) foot.remove();
      turnFeet.clear();
      return;
    }
    const turns = [];
    let cur = null;
    for (const node of kids) {
      if (node.classList.contains('turn-foot')) continue;
      const block = node.dataset.id !== undefined ? blocksNow[Number(node.dataset.id)] : null;
      if (block && block.kind === 'user' && !node.hidden) { cur = { key: block.id, head: node, nodes: [node], blocks: [block] }; turns.push(cur); }
      else if (cur && (block || node === statusEl)) { cur.nodes.push(node); if (block) cur.blocks.push(block); }
      else { node.classList.remove(...turnMarks); delete node.dataset.sum; }
    }
    const kept = new Set();
    const tail = turns[turns.length - 1];
    const reply = tail?.nodes.findLast(node => node.classList.contains('assistant'));
    watchStream([reply?.querySelector('.body'), statusEl?.querySelector('.live')]);
    const children = new Map(agents.map(a => [a.id, a]));
    // Claude identifies the delegated task by description, Gemini by tool-call ID.
    // Prefer the latest occurrence when the same task was requested more than once.
    if (agents.some(a => !a.codex)) {
      for (let i = turns.length - 1; i >= 0 && children.size; i--) {
        const turn = turns[i];
        for (const block of turn.blocks) for (const row of block.tools || []) {
          const child = children.get(row.id);
          const agent = child?.gemini ? child : agentFor(row, children);
          if (!agent) continue;
          (turn.agents ||= []).push(agent);
          children.delete(agent.id);
        }
      }
    }
    turns.forEach((turn, at) => {
      const last = at === turns.length - 1;
      // Activity can arrive before the saved item that associates it with its prompt.
      const attached = turn.agents || [];
      for (const id of turn.blocks[0].agentIDs || []) {
        if (children.has(id)) { attached.push(children.get(id)); children.delete(id); }
      }
      if (last) for (const agent of children.values()) if (!agent.finished) attached.push(agent);
      showTurnAgents(turn.head, attached);
      const live = last && !!statusEl && statusEl.parentNode === list && /\b(working|blocked)\b/.test(statusEl.className);
      // The two latest turns show in full; older ones fold to their header until opened.
      const folded = !live && (closedTurns.has(turn.key) || (!openTurns.has(turn.key) && at < turns.length - 2));
      let steps = 0, worked = '', tests = '', reply = null;
      const files = new Map();
      for (const b of turn.blocks) {
        if (b.kind === 'assistant' && b.text) reply = b.id;
        if (b.kind === 'tools') for (const row of (b.tools || [])) {
          steps++;
          if (readingMode) tests = testResult(row) || tests;
          if (row.isError || (row.name === 'edit' && !row.result)) continue;
          if (editTools.has(row.name) && row.path && (row.old != null || row.new != null || row.unified != null)) {
            const [add, del] = readingMode && row.unified == null
              ? [row.new, row.old].map(value => value ? value.replace(/\n$/, '').split('\n').length : 0)
              : diffCounts(row);
            const sum = files.get(row.path) || [0, 0];
            files.set(row.path, [sum[0] + add, sum[1] + del]);
          }
        }
        if (b.kind === 'note') { const m = /^Worked for (.+)$/.exec(b.text || ''); if (m) worked = m[1]; }
      }
      const bits = [];
      const review = readingMode && !live;
      const expanded = openSteps.has(turn.key);
      if (review) {
        if (steps) bits.push(`<button class="step-toggle" data-steps="${turn.key}" aria-expanded="${expanded}">${expanded ? '▾' : '▸'} ${steps} step${steps === 1 ? '' : 's'}${worked ? ' · ' + esc(worked) : ''}</button>`);
        else if (worked) bits.push(`<span>${esc(worked)}</span>`);
        if (tests) bits.push(tests);
        if (files.size) {
          let added = 0, removed = 0;
          for (const [a, d] of files.values()) { added += a; removed += d; }
          bits.push(`<button class="turn-files" data-review-turn="${turn.key}" title="Show the recorded edits for this turn">${files.size} file${files.size === 1 ? '' : 's'} <span class="add">+${added}</span><span class="del">−${removed}</span> ↗</button>`);
        }
        if (reply != null) bits.push(`<button class="save-reply" data-save-reply="${reply}" title="Save reply to project notes" aria-label="Save reply to project notes"><svg viewBox="0 0 20 20"><path d="M5 17V4q0-2 2-2h6q2 0 2 2v13l-5-3z"/></svg></button>`);
      } else {
      if (steps) bits.push(`<span class="pill">${steps} step${steps === 1 ? '' : 's'}</span>`);
      if (worked) bits.push(`<span class="pill">${esc(worked)}</span>`);
      const paths = Array.from(files.entries());
      paths.slice(0, 4).forEach(([path, [add, del]]) => {
        const where = hasGit ? 'data-changes' : `data-open-path="${esc(path)}"`;
        bits.push(`<span class="pill file" ${where} title="${esc(path)}">${esc(baseName(path))} <span class="add">+${add}</span>${del ? ` <span class="del">−${del}</span>` : ''}</span>`);
      });
      if (paths.length > 4) bits.push(`<span class="pill">${paths.length - 4} more file${paths.length - 4 === 1 ? '' : 's'}</span>`);
      }
      const footHTML = live || !bits.length ? '' : bits.join('');
      let foot = turnFeet.get(turn.key);
      if (footHTML) {
        if (!foot) { foot = el('<div class="turn-foot"></div>'); turnFeet.set(turn.key, foot); }
        if (foot.dataset.html !== footHTML) { foot.innerHTML = footHTML; foot.dataset.html = footHTML; }
        const tail = turn.nodes[turn.nodes.length - 1];
        if (tail.nextElementSibling !== foot) tail.after(foot);
        kept.add(turn.key);
      } else if (foot) { foot.remove(); turnFeet.delete(turn.key); foot = null; }
      const all = foot ? turn.nodes.concat([foot]) : turn.nodes;
      // What is visible last closes the card: the header itself when the turn is folded.
      const shown = folded ? [turn.head] : all.filter(n => !n.hidden);
      const end = shown[shown.length - 1];
      for (const node of all) {
        const block = node.dataset.id !== undefined ? blocksNow[Number(node.dataset.id)] : null;
        node.classList.toggle('turn-head', node === turn.head);
        node.classList.toggle('turn-mid', node !== turn.head);
        node.classList.toggle('turn-end', node === end);
        node.classList.toggle('turn-live', live);
        node.classList.toggle('turn-folded', folded);
        node.classList.toggle('steps-hidden', !!review && !expanded && block?.kind === 'tools' &&
          !(block.tools || []).some(row => row.running || row.isError || row.questions?.length || row.images?.length || row.name === 'ExitPlanMode'));
        node.classList.toggle('turn-worked', !!block && block.kind === 'note' && /^Worked for /.test(block.text || ''));
      }
      const sum = [];
      if (files.size) sum.push(`${files.size} file${files.size === 1 ? '' : 's'}`);
      else if (steps) sum.push(`${steps} step${steps === 1 ? '' : 's'}`);
      if (worked) sum.push(worked);
      turn.head.dataset.sum = folded ? sum.join(' · ') : '';
    });
    for (const [key, foot] of turnFeet) if (!kept.has(key)) { foot.remove(); turnFeet.delete(key); }
  }

  // MARK: Jump to latest, and the outline of prompts.
  const jump = el(`<button class="jump" type="button">↓ Latest</button>`);
  document.body.appendChild(jump);
  jump.addEventListener('click', () => { toBottom(); unseen = 0; updateJump(); });
  function updateJump() {
    const show = !nearBottom() && document.body.scrollHeight > window.innerHeight + 200;
    jump.classList.toggle('show', show);
    jump.textContent = unseen > 0 ? `↓ ${unseen} new` : '↓ Latest';
  }
  // The message box under the page takes its room from the page as it grows, and gives it back.
  // A view at the end stays as far from it as it was, so the last lines aren't left behind the
  // box; one scrolled up keeps the line at its top.
  let viewWidth = window.innerWidth, viewHeight = window.innerHeight, atEnd = true, fromEnd = 0;
  function noteEnd() {
    // The page has its new size before it hears of it: what counts then is where it was before.
    if (window.innerHeight !== viewHeight || window.innerWidth !== viewWidth) return;
    atEnd = nearBottom();
    fromEnd = document.body.scrollHeight - window.innerHeight - window.scrollY;
  }
  // Whether new text should be followed.
  function following() {
    if (performance.now() < gliding) return true;
    return window.innerHeight !== viewHeight || window.innerWidth !== viewWidth ? atEnd : nearBottom();
  }
  window.addEventListener('scroll', () => { noteEnd(); if (nearBottom()) unseen = 0; updateJump(); }, { passive: true });
  window.addEventListener('wheel', e => { if (e.deltaY < 0) gliding = 0; }, { passive: true });
  // Rows unfold and replies grow without a scroll.
  new ResizeObserver(noteEnd).observe(document.body);
  window.addEventListener('resize', () => {
    const sameWidth = window.innerWidth === viewWidth, glides = performance.now() < gliding;
    viewWidth = window.innerWidth; viewHeight = window.innerHeight;
    if (glides || (atEnd && !sameWidth)) toBottom();
    else if (atEnd) window.scrollTo(0, document.body.scrollHeight - window.innerHeight - fromEnd);
    noteEnd();
    updateJump();
  });

  // The request of the turn being read stays at the top of the view, so a long card's sides end
  // in its own rounded top instead of running off the page. One head at a time; it slides away
  // as its card ends. A request taller than a few lines isn't held: it would cover the page.
  // The held request's distance from the top of the view: clear of the panel's rounded edge.
  const pinGap = 8;
  let pinned = null, pinQueued = false;
  function pinTurn() {
    pinQueued = false;
    let next = null, top = 0;
    if (cardsOn) {
      for (const head of list.querySelectorAll('.turn-head')) {
        // Where the head lies in the flow, which a held head no longer tells: just above its card's first shown block.
        let body = head.nextElementSibling;
        while (body && !body.classList.contains('turn-head') && body.offsetParent === null) body = body.nextElementSibling;
        if (!body || body.classList.contains('turn-head')) continue;
        const height = head.offsetHeight;
        const natural = body.getBoundingClientRect().top - height;
        if (natural > pinGap) break;
        if (height > 96) continue;
        let end = body;
        while (end.nextElementSibling && !end.classList.contains('turn-end') && !end.nextElementSibling.classList.contains('turn-head')) end = end.nextElementSibling;
        const bottom = end.getBoundingClientRect().bottom;
        if (bottom <= 0) continue;
        next = head; top = Math.min(pinGap, bottom - height - 14);
      }
    }
    if (pinned && pinned !== next) { pinned.classList.remove('pinned'); pinned.style.top = ''; }
    pinned = next;
    if (pinned) { pinned.classList.add('pinned'); pinned.style.top = top + 'px'; }
  }
  function queuePin() { if (!pinQueued) { pinQueued = true; requestAnimationFrame(pinTurn); } }
  window.addEventListener('scroll', queuePin, { passive: true });
  window.addEventListener('resize', queuePin);

  const outline = el(`<nav class="outline" aria-label="Prompts"></nav>`);
  document.body.appendChild(outline);
  function renderOutline(blocks) {
    const prompts = blocks.filter(b => b.kind === 'user');
    if (prompts.length < 2) { outline.innerHTML = ''; outline.classList.remove('show'); return; }
    outline.classList.add('show');
    outline.innerHTML = prompts.slice(-40).map(b => `<a data-jump="${b.id}" title="${esc(b.text.slice(0, 120))}"></a>`).join('');
  }
  outline.addEventListener('click', e => {
    const a = e.target.closest('[data-jump]');
    if (!a) return;
    const entry = cache.get(Number(a.dataset.jump));
    if (entry) entry.el.scrollIntoView({ block: 'start', behavior: 'smooth' });
  });

  // MARK: Find in the conversation (⌘F).
  const finder = {
    open: false, matches: [], index: -1,
    bar: el(`<div class="find"><input type="text" placeholder="Find in conversation" aria-label="Find"><span class="count"></span><button type="button" data-prev aria-label="Previous">‹</button><button type="button" data-next aria-label="Next">›</button><button type="button" data-close aria-label="Close">✕</button></div>`),
    show() { this.open = true; this.bar.classList.add('show'); this.bar.querySelector('input').focus(); this.bar.querySelector('input').select(); },
    hide() { this.open = false; this.bar.classList.remove('show'); this.clear(); },
    clear() {
      document.querySelectorAll('mark.hit').forEach(m => m.replaceWith(document.createTextNode(m.textContent)));
      list.normalize(); this.matches = []; this.index = -1; this.bar.querySelector('.count').textContent = '';
    },
    refresh() {
      const q = this.bar.querySelector('input').value.trim().toLowerCase();
      this.clear();
      if (!q) return;
      const walker = document.createTreeWalker(list, NodeFilter.SHOW_TEXT);
      const nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      for (const node of nodes) {
        const text = node.nodeValue, lower = text.toLowerCase();
        let at = lower.indexOf(q);
        if (at < 0) continue;
        const frag = document.createDocumentFragment();
        let last = 0;
        while (at >= 0) {
          frag.appendChild(document.createTextNode(text.slice(last, at)));
          const m = document.createElement('mark'); m.className = 'hit'; m.textContent = text.slice(at, at + q.length);
          frag.appendChild(m); this.matches.push(m);
          last = at + q.length; at = lower.indexOf(q, last);
        }
        frag.appendChild(document.createTextNode(text.slice(last)));
        node.replaceWith(frag);
      }
      this.go(this.matches.length ? 0 : -1);
    },
    go(i) {
      this.matches.forEach(m => m.classList.remove('current'));
      this.index = i;
      this.bar.querySelector('.count').textContent = this.matches.length ? `${i + 1} of ${this.matches.length}` : 'No matches';
      if (i >= 0) { this.matches[i].classList.add('current'); this.matches[i].scrollIntoView({ block: 'center' }); }
    },
    step(d) { if (!this.matches.length) return; this.go((this.index + d + this.matches.length) % this.matches.length); }
  };
  document.body.appendChild(finder.bar);
  finder.bar.querySelector('input').addEventListener('input', () => finder.refresh());
  finder.bar.querySelector('input').addEventListener('keydown', e => {
    if (e.key === 'Enter') { e.preventDefault(); finder.step(e.shiftKey ? -1 : 1); }
    if (e.key === 'Escape') { e.preventDefault(); finder.hide(); }
  });
  finder.bar.addEventListener('click', e => {
    if (e.target.closest('[data-prev]')) finder.step(-1);
    if (e.target.closest('[data-next]')) finder.step(1);
    if (e.target.closest('[data-close]')) finder.hide();
  });
  document.addEventListener('keydown', e => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f') { e.preventDefault(); finder.show(); }
    else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'g') { e.preventDefault(); if (finder.open) finder.step(e.shiftKey ? -1 : 1); }
    else if (e.key === 'Escape') { if (finder.open) finder.hide(); else post({ type: 'interrupt' }); }
  });

  // MARK: Clicks
  function blockOf(target) {
    const node = target.closest('[data-id]');
    if (!node) return null;
    const entry = cache.get(Number(node.dataset.id));
    return entry ? entry.block : null;
  }
  list.addEventListener('click', e => {
    const action = e.target.closest('[data-steps],[data-review-turn],[data-save-reply]');
    if (readingMode && action) {
      if (action.dataset.steps != null) {
        const key = Number(action.dataset.steps);
        if (openSteps.has(key)) openSteps.delete(key); else openSteps.add(key);
        decorateTurns();
        if (openSteps.has(key)) cache.get(key)?.el.scrollIntoView({ block: 'start' });
      } else if (action.dataset.reviewTurn != null) {
        post({ type: 'reviewTurn', id: Number(action.dataset.reviewTurn), session: sessionID });
      } else {
        post({ type: 'saveReply', id: Number(action.dataset.saveReply), session: sessionID });
      }
      return;
    }
    // A click on a turn's header folds the turn or opens it; its buttons and a selection don't.
    const head = cardsOn ? e.target.closest('.turn-head') : null;
    if (head && !e.target.closest('.actions, button, a, img') && window.getSelection().isCollapsed) {
      const key = Number(head.dataset.id);
      if (head.classList.contains('turn-folded')) { closedTurns.delete(key); openTurns.add(key); }
      else { openTurns.delete(key); closedTurns.add(key); }
      decorateTurns();
      return;
    }
    const copy = e.target.closest('.copy');
    if (copy) {
      const code = copy.parentElement.querySelector('code');
      post({ type: 'copy', text: code ? code.textContent : '' });
      copy.textContent = 'Copied';
      setTimeout(() => { copy.textContent = 'Copy'; }, 1200);
      return;
    }
    const act = e.target.closest('[data-act]');
    if (act) {
      const block = blockOf(act);
      if (!block) return;
      if (act.dataset.act === 'copy') {
        post({ type: 'copy', text: block.text });
        const icon = act.closest('.prompt-tools');
        if (icon) { act.classList.add('copied'); act.setAttribute('aria-label', 'Copied'); }
        else act.textContent = 'Copied';
        setTimeout(() => {
          if (icon) { act.classList.remove('copied'); act.setAttribute('aria-label', 'Copy prompt'); }
          else act.textContent = 'Copy';
        }, 1200);
      }
      if (act.dataset.act === 'resend') post({ type: 'send', text: block.text });
      if (act.dataset.act === 'quote') post({ type: 'quote', text: block.text });
      if (readingMode && act.dataset.act === 'reuse') post({ type: 'reuse', id: block.id, session: sessionID });
      return;
    }
    const path = e.target.closest('[data-path]');
    if (path) { e.preventDefault(); post({ type: 'path', path: path.dataset.path }); return; }
    const link = e.target.closest('a[href]');
    if (link) { e.preventDefault(); post({ type: 'open', href: link.getAttribute('href') }); return; }
    const agent = e.target.closest('[data-agent]');
    if (agent) { e.stopPropagation(); post({ type: 'agent', id: agent.dataset.agent, session: sessionID }); return; }
    if (e.target.closest('[data-changes]')) { e.stopPropagation(); post({ type: 'changes' }); return; }
    const more = e.target.closest('[data-more]');
    if (more) { fullOutputs.add(more.dataset.more); const blockId = Number(more.closest('.tools').dataset.block); rerender(blockId); return; }
    const manage = e.target.closest('[data-manage]');
    if (manage) { post({ type: 'manage', command: manage.dataset.manage }); return; }
    const add = e.target.closest('[data-add]');
    if (add) { const id = Number(add.closest('[data-info]').dataset.info); openForms.add(id); rerender(id); return; }
    const infoAction = e.target.closest('[data-info-action]');
    if (infoAction) { post({ type: 'config', action: infoAction.dataset.infoAction, block: Number(infoAction.closest('[data-info]').dataset.info) }); return; }
    const cancel = e.target.closest('form.info-form [data-cancel]');
    if (cancel) { const id = Number(cancel.closest('[data-info]').dataset.info); openForms.delete(id); rerender(id); return; }
    const rowAction = e.target.closest('[data-action]');
    if (rowAction) {
      const hit = infoRow(rowAction);
      if (!hit || !hit.row) return;
      const action = rowAction.dataset.action;
      const key = `${hit.blockId}:${hit.i}`;
      if (action === 'remove' || action === 'uninstall' || action === 'disable') { confirming.set(key, action); rerender(hit.blockId); return; }
      post(configMessage(hit, action));
      return;
    }
    const confirm = e.target.closest('[data-confirm]');
    if (confirm) {
      const hit = infoRow(confirm);
      if (!hit) return;
      const key = `${hit.blockId}:${hit.i}`;
      const action = confirming.get(key);
      confirming.delete(key);
      if (confirm.dataset.confirm === 'yes' && action) post(configMessage(hit, action));
      rerender(hit.blockId);
      return;
    }
    const openPath = e.target.closest('[data-open-path]');
    if (openPath) { e.stopPropagation(); post({ type: 'path', path: openPath.dataset.openPath }); return; }
    const think = e.target.closest('.thinking');
    if (think) {
      const id = Number(think.dataset.think);
      if (openThoughts.has(id)) openThoughts.delete(id); else openThoughts.add(id);
      rerender(id);
      return;
    }
    const tools = e.target.closest('.tools');
    if (!tools) return;
    const blockId = Number(tools.dataset.block);
    const fold = e.target.closest('[data-fold]');
    if (fold) {
      if (openGroups.has(blockId)) openGroups.delete(blockId); else openGroups.add(blockId);
      rerender(blockId);
      return;
    }
    const row = e.target.closest('.tool.expandable');
    if (row) {
      const id = row.dataset.row;
      const wasOpen = row.querySelector('.chev') && row.querySelector('.chev').textContent === '▴';
      if (wasOpen) { openRows.delete(id); closedRows.add(id); } else { openRows.add(id); closedRows.delete(id); }
      rerender(blockId);
    }
  });

  function configMessage(hit, action) {
    const kind = hit.block.info.kind || '';
    const row = hit.row;
    if (kind === 'mcp') return { type: 'config', action: 'mcp-' + action, block: hit.blockId, name: row.name, arg: row.arg };
    if (kind === 'plugins') return { type: 'config', action: 'plugin-' + action, block: hit.blockId, name: row.name, arg: row.arg };
    if (kind === 'permissions') return { type: 'config', action: 'perm-' + action, block: hit.blockId, kind: row.name, rule: row.detail, arg: row.arg };
    return { type: 'config', action, block: hit.blockId, name: row.name, arg: row.arg };
  }

  function setTheme(theme) {
    const root = document.documentElement.style;
    if (theme.bg) root.setProperty('--bg', theme.bg);
    if (theme.fg) root.setProperty('--fg', theme.fg);
    document.body.classList.toggle('neutral', !!theme.neutral);
    document.body.classList.toggle('colorblind', !!theme.colorBlind);
    if (theme.accent) {
      root.setProperty('--accent', theme.accent);
      root.setProperty('--accent-soft', theme.accentSoft || theme.accent);
    }
    if (theme.mono) root.setProperty('--mono', theme.mono);
    if (theme.font) root.setProperty('--font', theme.font);
    if (theme.size) root.setProperty('--size', theme.size + 'px');
    const statusColors = { '--blue': '#56b4e9', '--amber': '#e69f00', '--green': '#009e73', '--red': '#d55e00', '--violet': '#cc79a7' };
    for (const [name, value] of Object.entries(statusColors)) {
      if (theme.colorBlind) root.setProperty(name, value); else root.removeProperty(name);
    }
    const mode = theme.cards && ['focus', 'review'].includes(theme.readingMode) ? theme.readingMode : '';
    if (cardsOn !== !!theme.cards || mode !== readingMode) {
      cardsOn = !!theme.cards;
      showStatus(cardStatus(providerStatus, false), false);
      readingMode = mode;
      document.body.classList.toggle('cards', cardsOn);
      document.body.classList.toggle('reading', !!mode);
      document.body.classList.toggle('focus-mode', mode === 'focus');
      decorateTurns();
    }
    const body = document.body.classList;
    ['width-wide', 'width-narrow', 'compact', 'bubbles-outline', 'bubbles-plain', 'no-times'].forEach(c => body.remove(c));
    if (theme.width === 'wide' || theme.width === 'narrow') body.add('width-' + theme.width);
    if (theme.density === 'compact') body.add('compact');
    if (theme.bubbles === 'outline' || theme.bubbles === 'plain') body.add('bubbles-' + theme.bubbles);
    if (theme.timestamps === false) body.add('no-times');
    const dark = theme.dark !== false;
    document.documentElement.classList.toggle('light', !dark);
    document.getElementById('hl-dark').disabled = !dark;
    document.getElementById('hl-light').disabled = dark;
    root.setProperty('--muted', dark ? '#8d8d93' : '#6b6b70');
    root.setProperty('--faint', dark ? '#6f6f75' : '#8a8a90');
  }

  setInterval(tick, 1000);
  // Session and block IDs are checked on both sides of the reused WebKit page.
  // Older blocks are built in batches. The caller can retry until the node exists.
  function reveal(id, session) {
    const node = cache.get(id)?.el;
    if (session !== sessionID || !node?.isConnected || node.hidden) return false;
    if (cardsOn) {
      let key = id;
      while (key >= 0 && (blocksNow[key]?.kind !== 'user' || cache.get(key)?.el.hidden)) key--;
      if (key >= 0) {
        closedTurns.delete(key);
        openTurns.add(key);
        if (node.classList.contains('steps-hidden')) openSteps.add(key);
        decorateTurns();
      }
    }
    if (!node.getClientRects().length) return false;
    node.scrollIntoView({block:'center', behavior:'instant'});
    if (!reducedMotion.matches) node.animate(
      {backgroundColor:['rgba(88,198,162,.24)', 'transparent']}, {duration:1300, easing:'ease-out'});
    return true;
  }
  window.omux = { render, setTheme, toBottom, reveal, find: () => finder.show() };
  post({ type: 'ready' });
})();
