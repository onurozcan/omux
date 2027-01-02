// The transcript view's page. Swift calls omux.setTheme and omux.render; the page posts
// {type: 'open', href}, {type: 'copy', text}, {type: 'changes'}, {type: 'path', path, line},
// {type: 'agent', id}, {type: 'send', id}, {type: 'fork', id}, {type: 'reuse', id},
// {type: 'reviewTurn', id}, {type: 'saveReply', id}, {type: 'quote', text},
// {type: 'compose', text?}, {type: 'interrupt'}, {type: 'manage', command},
// {type: 'config', ...}, {type: 'rendered', session} and {type: 'ready'} through the omux
// handler. render() gets `blocks` as null when the
// conversation didn't change, else {full, total, blocks}: the blocks that changed (or all of
// them), each with a revision. Ids equal positions, so the page keeps them in an array by id.
(function () {
  'use strict';
  const { post, esc, el, fold, codeBlock, keepTabs, tokenizer, pictureURL, lineOf, sanitize } = window.page;
  const list = document.getElementById('list');
  // Room under the conversation in place of a line that went away: a page that gets a little
  // shorter would move everything on it down for whoever is at its end. What comes next fills it.
  const tail = document.getElementById('tail');
  let held = 0;
  const cache = new Map();      // block id -> { block, rev, el }
  // What the user opened, per session: a page shows one session at a time and switches between
  // them. Each opens at its newest words, with what was opened in it still open.
  const sessions = new Map();
  let sessionID = null;
  let openRows = new Set();     // tool row ids the user expanded
  let closedRows = new Set();   // rows open by themselves (a running command's) the user closed
  let openGroups = new Set();   // tool blocks the user unfolded
  let openThoughts = new Set();
  let openPrompts = new Set();  // long messages of the user's own, shown whole
  let fullOutputs = new Set();
  let openForms = new Set();
  let confirming = new Map();   // a row's key -> action awaiting confirmation
  const askedForms = new Set(); // lists that opened with their form
  function sessionState(id) {
    let s = sessions.get(id);
    if (!s) { s = { openRows: new Set(), closedRows: new Set(), openGroups: new Set(), openThoughts: new Set(), openPrompts: new Set(), fullOutputs: new Set(), openForms: new Set(), confirming: new Map() }; sessions.set(id, s); }
    return s;
  }
  let openedAt = -Infinity;
  function switchSession(id) {
    sessionID = id;
    openedAt = performance.now();
    hidePicture();
    unseen = 0;
    finder.at = []; finder.index = -1;
    const s = sessionState(id);
    openRows = s.openRows; closedRows = s.closedRows; openGroups = s.openGroups; openThoughts = s.openThoughts; openPrompts = s.openPrompts;
    fullOutputs = s.fullOutputs; openForms = s.openForms; confirming = s.confirming;
    openTurns = s.openTurns ||= new Set();
    closedTurns = s.closedTurns ||= new Set();
    openSteps = s.openSteps ||= new Set();
    // It opens as it did the first time, at its newest words and with the older turns put away.
    s.from = undefined;
  }
  // What a phone keeps: the chats it showed last, each with how far it had come. One it goes back
  // to is there at once, and only what changed since has to be sent. On the Mac nothing is stamped.
  let stamp = null, around = null;
  const keptMost = 8;
  function keep() {
    const s = sessions.get(sessionID);
    if (!s || !stamp) return;
    s.kept = coming.size ? null : { stamp, around, blocks: blocksNow };
    // The one left last comes last.
    sessions.delete(sessionID); sessions.set(sessionID, s);
    for (const old of [...sessions.values()].filter(s => s.kept).slice(0, -keptMost)) { old.kept = null; old.pictures = null; }
  }
  function has(id) {
    const s = sessions.get(id), at = id === sessionID ? !coming.size && stamp : s?.kept?.stamp;
    return at ? { ...at, pictures: [...(s?.pictures?.keys() || [])] } : null;
  }
  // Draws a session as it was here last, at its end. Gives what that was; null when it isn't here any more.
  function reopen(id) {
    if (id === sessionID) { keep(); sessionID = null; }
    const kept = sessions.get(id)?.kept;
    if (!kept) return null;
    render({ ...kept.around, session: id, blocks: { full: true, total: kept.blocks.length, blocks: kept.blocks } });
    return has(id);
  }
  let statusEl = null, agents = [], blocksNow = [], unseen = 0, hasGit = false, canCommit = false, backFrom = null, leaving = null;
  // While the agent works, queued prompts are on the compose box instead of in the stream;
  // when it isn't working they show as dashed bubbles in place.
  let nestQueued = false;
  // A long conversation is drawn tail first: the newest blocks now, the rest in idle time above them.
  let pendingBuild = [];   // ids not built yet, ascending
  const pendingSet = new Set();
  const coming = new Set();   // of these, the ones that aren't here yet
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

  function nearBottom() {
    return window.innerHeight + window.scrollY >= document.body.scrollHeight - 120;
  }
  // Until when a smooth scroll to the end may still be under way: the end is not reached yet
  // then, and the view belongs there all the same.
  let gliding = 0;
  function toBottom(smooth) {
    parted = false;
    gliding = smooth ? performance.now() + 600 : 0;
    if (smooth && !reducedMotion.matches && document.body.scrollHeight - (window.innerHeight + window.scrollY) < 1200) {
      window.scrollTo({ top: document.body.scrollHeight, behavior: 'smooth' });
    } else {
      window.scrollTo(0, document.body.scrollHeight);
    }
  }

  // Pictures reach the page as data URLs omux made itself, but a record holds whatever its writer
  // put there: a tool's result, a transcript copied from another machine.
  // A phone gets each picture by itself, after the words it belongs to. Until then its name stands for it.
  const pictureName = /^picture:[0-9a-f]{16}$/;
  function pictureHTML(src, cls, alt) {
    if (pictureName.test(src)) return `<img class="${cls}" data-picture="${src}" alt="">`;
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
    code: codeBlock,
    link(token) {
      const text = this.parser.parseInline(token.tokens);
      return `<a href="${esc(token.href)}" title="${esc(token.title || '')}">${text}</a>`;
    }
  };
  marked.use({ renderer, tokenizer, gfm: true, breaks: false });

  // What a reply may be made of once marked is done with it: structure, emphasis, code and
  // links. The renderer above already escapes what the model wrote as markup; this is the
  // second lock, so that a way past it leaves text on the page and not an element.
  const replyTags = {
    P: [], BR: [], HR: [], EM: [], STRONG: [], DEL: [], BLOCKQUOTE: [], UL: [], OL: ['start'], LI: [],
    H1: [], H2: [], H3: [], H4: [], H5: [], H6: [], TABLE: [], THEAD: [], TBODY: [], TR: [], TH: ['align'], TD: ['align'],
    PRE: [], CODE: ['class'], SPAN: ['class'], A: ['href', 'title'], IMG: ['src', 'alt'],
    INPUT: ['type', 'checked', 'disabled'], BUTTON: ['class', 'type']
  };
  function markdown(text) {
    const visit = (node, written) => node.tagName !== 'IMG' || pictureURL.test(written.src || '');
    try { return sanitize(marked.parse(keepTabs(text)), { tags: replyTags, visit }).innerHTML; } catch (e) { return `<p>${esc(text)}</p>`; }
  }

  // Paths like src/app/layout.tsx or ./build.sh:12 become links that open the file preview.
  const pathPattern = /(?<![\w@/.-])((?:\.{1,2}\/|~\/|\/)?(?:[\w.-]+\/)+[\w.-]+\.[A-Za-z0-9]{1,8})(?::\d+|#L\d+(?:-L?\d+)?)?(?![\w/])/g;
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
        a.setAttribute('role', 'link');
        a.tabIndex = 0;
        a.dataset.path = m[1];
        a.dataset.line = lineOf(m[0]);
        a.textContent = m[0];
        frag.appendChild(a);
        last = m.index + m[0].length;
      }
      frag.appendChild(document.createTextNode(text.slice(last)));
      node.replaceWith(frag);
    }
  }

  // The time of day, and the day too when it isn't today.
  // In the clock the Mac is set to: a page only knows the language.
  let clock24;
  function timeOf(ms) {
    if (!ms) return '';
    const at = new Date(ms), day = at.toDateString() === new Date().toDateString() ? {} : { month: 'short', day: 'numeric' };
    const clock = clock24 === undefined ? { hour: '2-digit' } : clock24 ? { hour: '2-digit', hourCycle: 'h23' } : { hour: 'numeric', hourCycle: 'h12' };
    return at.toLocaleString([], { ...day, ...clock, minute: '2-digit' });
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
    // A line break at the end closes the last line, it doesn't start another.
    let [a, b] = [oldText, newText].map(text => text ? text.replace(/\n$/, '').split('\n') : []);
    // An edit names whole passages: only what lies between their equal ends is compared.
    let head = 0, tail = 0;
    while (head < a.length && head < b.length && a[head] === b[head]) head++;
    while (tail < Math.min(a.length, b.length) - head && a.at(-1 - tail) === b.at(-1 - tail)) tail++;
    const before = a.slice(0, head).map(l => ['=', l]), after = a.slice(a.length - tail).map(l => ['=', l]);
    a = a.slice(head, a.length - tail); b = b.slice(head, b.length - tail);
    // As much as DiffPreview.lines compares: Review counts the same lines then.
    if (a.length * b.length > 160000) {
      return before.concat(a.map(l => ['d', l]), b.map(l => ['a', l]), after);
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
    return before.concat(out, after);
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
    const cap = 160, first = lines.findIndex(([k]) => k === 'a' || k === 'd');
    // Gemini names the whole file: a change further down than the box goes starts it.
    const from = first < cap ? 0 : first - 3;
    let html = from ? `<div class="more">${from} more lines</div>` : '';
    lines.slice(from, from + cap).forEach(([k, l]) => {
      const mark = k === 'a' ? '+' : k === 'd' ? '−' : ' ';
      html += `<div class="${k === 'a' ? 'a' : k === 'd' ? 'd' : k === 'h' ? 'h' : 'c'}"><span class="mark">${mark}</span>${esc(l)}</div>`;
    });
    if (lines.length > from + cap) html += `<div class="more">${lines.length - from - cap} more lines</div>`;
    return `<div class="diff">${html}</div>`;
  }
  function diffCounts(row) {
    if (row.unified != null) {
      const ls = row.unified.split('\n');
      return [ls.filter(l => l.startsWith('+') && !l.startsWith('+++')).length, ls.filter(l => l.startsWith('-') && !l.startsWith('---')).length];
    }
    const lines = lineDiff(row.old, row.new);
    return ['a', 'd'].map(kind => lines.filter(line => line[0] === kind).length);
  }

  // An MCP tool is named mcp__server__tool; the server and the tool are what a person reads.
  function mcpParts(name) {
    const parts = /^mcp__(.+?)__(.+)$/.exec(name || '');
    return parts && { server: parts[1].replace(/^plugin_[^_]+_|^claude_ai_/, '').replaceAll('_', ' '), tool: parts[2].replace(/_+/g, ' ') };
  }
  function toolLabel(name) {
    const mcp = mcpParts(name);
    return mcp ? `${mcp.server} · ${mcp.tool}` : name;
  }
  // "run_model" and "EnterPlanMode" as words: "Run model", "Enter plan mode".
  function sentence(name) {
    const words = (name || '').replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/[_\s-]+/g, ' ').trim().toLowerCase();
    return words.charAt(0).toUpperCase() + words.slice(1);
  }

  // In a chat a step reads as a line of plain words. What the known tools do, the picture that
  // goes with it, and whether what they were called with says more than the words do.
  const stepIcons = {
    run: '<path d="m3.5 4.5 3.5 3.5-3.5 3.500M8.5 11.500h4"/>',
    file: '<path d="M4 2.500h5l3 3v8H4zM9 2.500v3h3"/>',
    edit: '<path d="m3 13 .6-2.800L10.7 3 13 5.300l-7.2 7.100z"/>',
    search: '<circle cx="7" cy="7" r="4"/><path d="m10 10 3.2 3.2"/>',
    web: '<circle cx="8" cy="8" r="5.5"/><path d="M2.5 8h11M8 2.500c1.8 1.7 2.6 3.5 2.6 5.500S9.8 11.8 8 13.500C6.2 11.8 5.4 10 5.4 8S6.2 4.2 8 2.5"/>',
    agent: '<circle cx="8" cy="5.5" r="2.5"/><path d="M3.5 13.200c.4-2.7 2-4.2 4.5-4.200s4.1 1.5 4.5 4.2"/>',
    plug: '<path d="M6 2.500v3M10 2.500v3M4.5 5.500h7V8a3.5 3.5 0 0 1-7 0zM8 11.500v2"/>',
    ask: '<path d="M3 3.500h10v7H8.500L5.5 13v-2.500H3z"/>'
  };
  const steps = {
    Bash: ['', 'run'], Shell: ['', 'run'], PowerShell: ['', 'run'], execute: ['', 'run'], Monitor: ['Watch', 'run'],
    Read: ['Read', 'file'], read: ['Read', 'file'], LS: ['List', 'file'],
    Edit: ['Edit', 'edit'], edit: ['Edit', 'edit'], MultiEdit: ['Edit', 'edit'], NotebookEdit: ['Edit', 'edit'], Write: ['Write', 'edit'],
    Grep: ['Search for', 'search'], Glob: ['Find', 'search'], Search: ['Search for', 'search'], search: ['Search for', 'search'],
    WebSearch: ['Search the web for', 'web'], WebFetch: ['Open', 'web'], fetch: ['Open', 'web'],
    Task: ['Agent', 'agent'], Agent: ['Agent', 'agent'], SendMessage: ['Message an agent', 'agent', true],
    TaskStop: ['Stop a background task', 'run', true], KillShell: ['Stop a background task', 'run', true],
    TaskOutput: ['Check a background task', 'run', true], BashOutput: ['Check a background task', 'run', true],
    ToolSearch: ['Look up tools', 'plug', true], Skill: ['Use the skill', 'plug'],
    AskUserQuestion: ['Ask', 'ask'], request_user_input: ['Ask', 'ask'], ExitPlanMode: ['Plan', 'ask', true], Compact: ['', 'plug']
  };
  function stepOf(row, detail) {
    if (row.title) return { icon: (steps[row.name] || ['', 'run'])[1], text: row.title };
    const mcp = mcpParts(row.name), known = steps[row.name];
    if (mcp) return { icon: 'plug', verb: sentence(mcp.tool), text: detail === toolLabel(row.name) ? '' : detail, where: mcp.server };
    if (known) return { icon: known[1], verb: known[0], text: known[2] ? '' : detail, code: known[1] === 'run' && !known[0] };
    return { icon: 'plug', verb: sentence(row.name), text: detail === row.name ? '' : detail };
  }

  // MARK: Tool rows
  const editTools = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'edit']);
  // A change to a file that is under way, or waits for the user's yes.
  const changing = row => row.running && editTools.has(row.name);
  const readTools = new Set(['Read', 'Grep', 'Glob', 'LS', 'Search', 'WebFetch', 'WebSearch']);
  function tagClass(name) {
    if (editTools.has(name)) return 'edit';
    if (name === 'Bash' || name === 'Shell') return 'bash';
    if (readTools.has(name)) return 'read';
    if (name === 'Task' || name === 'Agent') return 'task';
    return 'other';
  }
  function agentFor(row, remaining) {
    // Claude Code names the agent once the call has its result; until then its task tells which.
    if (row.agent) return agents.find(a => (a.id === row.agent || a.id === 'agent-' + row.agent) && (!remaining || remaining.has(a.id))) || null;
    if (row.name !== 'Task' && row.name !== 'Agent') return null;
    return agents.find(a => !a.codex && !a.gemini && (!remaining || remaining.has(a.id)) &&
      (a.description === row.detail || (row.detail?.endsWith('…') && a.description.startsWith(row.detail.slice(0,-1))))) || null;
  }
  // Makes a button of what isn't one: Tab stops there, Return and Space press it. The key finds
  // it again when its block is drawn anew.
  const pressable = (key, open) => ` role="button" tabindex="0" data-key="${esc(key)}"${open == null ? '' : ` aria-expanded="${open}"`}`;
  function rowOpen(row) {
    if (openRows.has(row.id)) return true;
    // What a running command prints shows as it comes, and folds away when it's done. A failed
    // one says why on its own line; all it printed is one click away. In a chat a row opens
    // with a click only: nothing there opens and closes by itself.
    return !chatOn && !!row.running && !!row.output && !closedRows.has(row.id);
  }

  // Not by the user, who may want to know: such a step isn't put away with the others.
  const refused = row => !!row.isError && row.result === 'Not allowed';
  // What the user turned down themselves went as they wanted.
  const broke = row => !!row.isError && row.result !== 'Declined';

  // The row says what a command is for, or has room for the start of it: the command itself then
  // stands in the opened step.
  const hidesCommand = row => !!row.command && (!!row.title || row.command.length > 90 || row.command.includes('\n'));

  function outputHTML(row) {
    // The plan as its card showed it, to come back to once it is answered.
    if (row.name === 'ExitPlanMode' && row.new) return `<div class="output words assistant"><div class="body">${markdown(row.new)}</div></div>`;
    const text = row.output || '';
    let body;
    if (row.running) {
      body = esc(text.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').replace(/[^\n]*\r(?!\n)/g, '').trimEnd().split('\n').slice(-8).join('\n'));
    } else if (text.length > 5000 && !fullOutputs.has(row.id)) {
      const hidden = text.length - 4500;
      body = esc(text.slice(0, 3000)) + `\n<span class="more-output" data-more="${esc(row.id)}"${pressable(row.id + ' more')}>… ${hidden.toLocaleString()} characters hidden · show all</span>\n` + esc(text.slice(-1500));
    } else {
      body = esc(text);
    }
    const ran = hidesCommand(row) ? `<div class="ran"><code>${esc(row.command)}</code><button class="copy" type="button">Copy</button></div>` : '';
    if (row.trimmed) body = '<span class="gone">Older output was dropped to save memory; the terminal keeps it.</span>';
    return `<div class="output${row.isError ? ' error' : ''}">${ran}${body ? `<div class="printed">${body}</div>` : ''}</div>`;
  }

  // The pictures of a block's steps, small, in one strip under its rows: a row stays one line,
  // and the strip only ever grows. What the agent just looked at goes away with the other
  // steps once the answer is there; a picture a tool made stays.
  function shotsHTML(rows) {
    let html = '';
    for (const row of rows) (row.images || []).forEach((src, i) => {
      if (!pictureURL.test(src) && !pictureName.test(src)) return;
      const name = row.path ? baseName(row.path) : row.detail || toolLabel(row.name), key = `${row.id}:${i}`;
      const small = shrunk.get(key);
      html += `<button type="button" class="shot${row.name === 'Read' ? ' looked' : ''}" data-shot="${esc(key)}" title="${esc(name)}" aria-label="${esc('Show ' + name)}">` +
        `<img alt=""${small ? ` src="${esc(small)}"` : ''}></button>`;
    });
    return html && `<div class="shots">${html}</div>`;
  }
  // A screenshot is many megabytes once drawn, however small it stands on the page: the strip
  // gets copies of the size it shows, made one after the other.
  const shrunk = new Map();
  let shrinking = Promise.resolve();
  function shotSource(key, block) {
    const at = key.lastIndexOf(':'), row = (block?.tools || []).find(r => r.id === key.slice(0, at));
    const src = row?.images?.[Number(key.slice(at + 1))];
    return src && pictureURL.test(src) ? src : null;
  }
  function shrinkShots(node, block) {
    for (const shot of node.querySelectorAll('.shot')) {
      const key = shot.dataset.shot, src = shotSource(key, block);
      if (!src || shrunk.has(key)) continue;
      shrinking = shrinking.then(async () => {
        if (!shrunk.has(key)) {
          const full = new Image();
          full.src = src;
          try { await full.decode(); } catch { return; }
          const scale = Math.max(192 / full.naturalWidth, 128 / full.naturalHeight);
          const canvas = document.createElement('canvas');
          canvas.width = 192; canvas.height = 128;
          const w = full.naturalWidth * scale, h = full.naturalHeight * scale;
          // The top of a page says more about it than its middle.
          canvas.getContext('2d').drawImage(full, (192 - w) / 2, 0, w, h);
          if (shrunk.size > 200) shrunk.clear();
          shrunk.set(key, canvas.toDataURL('image/jpeg', 0.82));
        }
        document.querySelectorAll(`.shot[data-shot="${CSS.escape(key)}"] img`).forEach(img => { img.src = shrunk.get(key); });
      });
    }
  }
  const hasPictures = block => block.images?.length || (block.tools || []).some(row => row.images?.length);
  function putPictures(block) {
    const known = sessions.get(sessionID)?.pictures;
    if (known && hasPictures(block)) for (const part of [block, ...(block.tools || [])]) if (part.images) part.images = part.images.map(src => known.get(src) || src);
    return block;
  }
  async function takePictures(found) {
    const known = sessionState(sessionID).pictures ||= new Map(), session = sessionID, shown = [];
    for (const [name, src] of Object.entries(found)) if (pictureName.test(name) && pictureURL.test(src)) known.set(name, src);
    for (const block of blocksNow) {
      if (!hasPictures(block)) continue;
      putPictures(block);
      const node = cache.get(block.id)?.el;
      if (!node) continue;
      for (const img of node.querySelectorAll('img[data-picture]')) if (known.has(img.dataset.picture)) { img.src = known.get(img.dataset.picture); shown.push(img); }
      shrinkShots(node, block);
    }
    await Promise.all(shown.map(img => img.decode().catch(() => {})));
    if (session !== sessionID || !shown.length) return;
    // They take their own size now, and the view stays where it is.
    const reading = following() ? null : whatIsRead();
    for (const img of shown) img.removeAttribute('data-picture');
    if (reading) keepReading(reading); else toBottom();
  }
  // One picture over the page, as large as it fits. A click or Escape puts it away.
  const viewer = el('<div class="viewer" role="dialog" aria-modal="true" aria-label="Picture" tabindex="-1" hidden><img alt=""></div>');
  document.body.appendChild(viewer);
  function showPicture(src, name) {
    viewer.firstChild.src = src;
    viewer.firstChild.alt = name || '';
    viewer.hidden = false;
    viewer.focus();
  }
  function hidePicture() { viewer.hidden = true; viewer.firstChild.removeAttribute('src'); }
  viewer.addEventListener('click', hidePicture);

  function toolRowHTML(row, block) {
    const tag = tagClass(row.name);
    const question = row.name === 'AskUserQuestion' || row.name === 'request_user_input';
    // A failed or declined edit can still contain its proposed diff. Show the
    // reason it was declined and keep it out of the changed-file count.
    const plan = row.name === 'ExitPlanMode';
    const hasDiff = !plan && !row.isError && (row.old != null || row.new != null || row.unified != null);
    const hasOutput = !!row.output || plan && !!row.new || hidesCommand(row);
    const expandable = row.trimmed ? !!row.command && hasOutput : hasDiff || hasOutput;
    const open = expandable && rowOpen(row);
    const agent = row.name === 'SendMessage' ? null : agentFor(row);
    let meta;
    if (agent && !agent.finished) {
      meta = `<span class="running agent" data-agent="${esc(agent.id)}"${pressable(row.id + ' agent')}><span class="${agent.blocked ? 'dot pulse amber' : 'spin'}"></span>${esc(agent.activity)} · ${esc(agent.elapsed)}</span>`;
    } else if (agent) {
      meta = `<span class="meta agent" data-agent="${esc(agent.id)}"${pressable(row.id + ' agent')}>done · ${esc(agent.elapsed)} ↗</span>`;
    } else if (question && row.running) {
      meta = '';
    } else if (row.running) {
      meta = chatOn ? '<span class="running" role="img" aria-label="Running"><span class="spin"></span></span>' : '<span class="running"><span class="spin"></span>Running</span>';
    } else if (row.isError && row.trouble) {
      const why = `${row.result || 'Failed'}: ${row.trouble}`;
      meta = `<span class="meta ${broke(row) ? 'error' : 'reason'}" title="${esc(why)}">${esc(chatOn && broke(row) ? row.trouble : why)}</span>`;
    } else if (row.trimmed) {
      meta = `<span class="meta${broke(row) ? ' error' : ''}" title="Older output was dropped to save memory; the terminal keeps it">${esc(row.result || 'Done')}</span>`;
    } else if (hasDiff) {
      const [add, del] = diffCounts(row);
      meta = `<span class="meta">${row.line ? `<span class="line">L${row.line}</span>` : ''}<span class="add">+${add}</span><span class="del">−${del}</span></span>` +
             (block.claude && hasGit ? `<span class="changes" data-changes${pressable(row.id + ' changes')}>Changes ↗</span>`
              : row.path ? `<span class="changes" data-open-path="${esc(row.path)}" data-line="${row.line || 0}"${pressable(row.id + ' changes')}>Open ↗</span>` : '');
    } else {
      // That a step is done goes without saying in a chat, and a picture it looked at shows below.
      const plain = chatOn && !row.isError && ((row.result || 'Done') === 'Done' || (row.images || []).length);
      meta = plain ? '' : `<span class="meta${broke(row) ? ' error' : ''}">${esc(row.result || 'Done')}</span>`;
    }
    const chev = expandable ? `<span class="chev" data-open="${open}">${chevron}</span>` : chatOn ? '<span class="chev"></span>' : '';
    const topics = question && (row.questions || []).map(q => q.header || q.text).filter(Boolean).join(' · ');
    const detail = question ? topics || 'Input requested' : row.detail || (plan || row.name === 'Task' && agent ? '' : toolLabel(row.name));
    const about = row.path || row.command || (detail.length > 90 ? detail : '');
    // Its words are the button, not the row: that can hold others.
    const words = (expandable ? pressable(row.id, open) : '') + (plan ? ' aria-label="Plan"' : '') + (about ? ` title="${esc(about.slice(0, 600))}"` : '');
    let html = `<div class="tool${expandable ? ' expandable' : ''}${broke(row) ? ' failed' : ''}${refused(row) ? ' refused' : ''}" data-row="${esc(row.id)}">`;
    if (chatOn) {
      const step = stepOf(row, detail);
      const verb = step.verb ? `<span class="verb">${esc(step.verb)}</span>${step.text ? ' ' : ''}` : '';
      const where = step.where ? `<span class="where">${esc(step.where)}</span>` : '';
      html += `<svg class="step-icon" viewBox="0 0 16 16" aria-hidden="true">${stepIcons[step.icon]}</svg>` +
        `<span class="detail says${step.code ? ' code' : ''}"${words}>${verb}${esc(step.text || '')}${where}</span>${meta}${chev}</div>`;
    } else {
      html += `<span class="tag ${tag}">${esc(question ? 'Ask' : plan ? 'Plan' : toolLabel(row.name))}</span>` +
        `<span class="detail${row.title ? ' says' : ''}"${words}><span>${esc(row.title || detail)}</span></span>${meta}${chev}</div>`;
    }
    if (open && hasDiff) html += diffHTML(row);
    else if (open && hasOutput) html += outputHTML(row);
    return html;
  }

  // From the fifth step on the earlier ones share one line, so the block keeps its height
  // while the agent works.
  function toolsHTML(block) {
    const rows = block.tools || [];
    const early = rows.slice(0, -3).filter(r => !refused(r));
    const long = rows.length > 4 && early.length > 0, folded = long && !openGroups.has(block.id);
    let html = '';
    if (long) {
      const earlier = folded ? early : rows, n = earlier.length;
      const bits = [folded ? `${n} earlier step${n === 1 ? '' : 's'}` : `${n} steps`];
      const running = folded ? earlier.filter(r => r.running).length : 0, failed = folded ? earlier.filter(broke).length : 0;
      if (running) bits[0] += `<span class="running"> · ${running} running</span>`;
      if (failed) bits.push(`${failed} failed`);
      html += `<div class="fold" data-fold${pressable('fold', !folded)}><span class="chev" data-open="${!folded}">${chevron}</span>${bits.join(' · ')}</div>`;
    }
    rows.forEach((r, i) => { if (!folded || i >= rows.length - 3 || refused(r)) html += toolRowHTML(r, block); });
    return `<div class="tools" data-block="${block.id}">${html}${shotsHTML(rows)}</div>`;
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
    const save = `<button type="button" data-quote-reply title="Puts this answer, or what you selected in it, into the message box">Quote</button>` +
      `<button type="button" class="save-this" data-save-reply="${block.id}">Save to notes</button>`;
    let foot = '';
    if (block.model || block.tokensOut != null) {
      const bits = [];
      if (block.model) bits.push(esc(shortModel(block.model)));
      if (block.tokensIn != null) bits.push('ctx ' + tokens(block.tokensIn));
      if (block.tokensOut != null) bits.push('out ' + tokens(block.tokensOut));
      foot = `<div class="foot"><span>${bits.join(' · ')}</span><span class="actions"><button type="button" data-act="copy">Copy</button>${save}</span></div>`;
    } else {
      foot = `<div class="foot"><span></span><span class="actions"><button type="button" data-act="copy">Copy</button>${save}</span></div>`;
    }
    if (block.plan) return `<div class="assistant plan"><div class="body"><div class="plan-head">Plan</div>${markdown(block.text)}</div>${foot}</div>`;
    return `<div class="assistant"><div class="body">${markdown(block.text)}</div>${foot}</div>`;
  }

  // Queued by Claude Code ("queued"), or sent and not yet confirmed as queued ("queuing").
  function isQueued(b) { return b && b.kind === 'user' && (b.pending === 'queued' || b.pending === 'queuing'); }
  // Claude Code reads its queue between tool calls, so a long tool call is what a queued prompt
  // waits on; Codex only takes its queue once the turn ends.
  let queueReadsMidTurn = false;
  // Keep the controls in the header. Their footprint stays fixed when the time fades out.
  const forkButton = `<button type="button" data-act="fork" title="New session from here" aria-label="New session from here"><svg viewBox="0 0 20 20"><circle cx="5" cy="4" r="2"/><circle cx="15" cy="4" r="2"/><circle cx="5" cy="16" r="2"/><path d="M5 6v8M15 6q0 4-5 4t-5 3"/></svg></button>`;
  const goesBack = block => backFrom !== null && block.id >= backFrom;
  const backButton = shown => `<button type="button" class="go-back" data-act="back"${shown ? '' : ' hidden'} title="Go back to before this message" aria-label="Go back to before this message"><svg viewBox="0 0 20 20"><path d="M8 4 3 9l5 5M4 9h8q5 0 5 5v2"/></svg><span>Go back</span></button>`;
  const promptActions = (fork, said, back) => `<div class="actions" role="group" aria-label="Prompt actions">
    ${said ? backButton(back) : ''}
    <button type="button" data-act="copy" title="Copy prompt" aria-label="Copy prompt"><svg viewBox="0 0 20 20"><rect x="7" y="7" width="10" height="10" rx="2"/><path d="M12 4V3a1 1 0 0 0-1-1H4a2 2 0 0 0-2 2v7a1 1 0 0 0 1 1h1"/></svg><svg class="check" viewBox="0 0 20 20"><path d="m3 10 4 4L17 4"/></svg></button>
    <button type="button" data-act="quote" title="Quote in draft" aria-label="Quote in draft"><svg viewBox="0 0 20 20"><path d="M3 9h5v6H3v-4c0-3 1-5 4-6M12 9h5v6h-5v-4c0-3 1-5 4-6"/></svg></button>
    <button type="button" data-act="resend" title="Send again" aria-label="Send again"><svg viewBox="0 0 20 20"><path d="m2.5 3 15 7-15 7 2-7-2-7Zm2 7h7"/></svg></button>
    ${fork ? forkButton : ''}<button type="button" class="reuse-turn" data-act="reuse" title="Reuse prompt in draft" aria-label="Reuse prompt in draft"><svg viewBox="0 0 20 20"><path d="M3 17l1-4L13.5 3.5a1.8 1.8 0 0 1 3 3L7 16zM12 5l3 3"/></svg></button>
  </div>`;
  function queueHint() { return queueReadsMidTurn ? 'read once the running tool call returns' : 'sent when the turn ends'; }
  // omux hands a conversation from one agent to the other with a prompt that names a file. The
  // chat says so in a line, and shows only what the user wrote.
  const handoffPrompt = /^(?:Continue my work from a conversation with|I continued this work with) (.+?) in this folder.*? Read \S.*? first: it has [^]*? the files touched\.(?: Then (carry on from the last request|go on with this message): ([^]*))?$/;
  const switchNote = /^Continued with .+? after (.+)$/;
  function asked(text) {
    const m = handoffPrompt.exec(text || '');
    if (!m) return { text };
    return { from: m[1], text: m[3] || 'Go on where the conversation stopped.', again: m[2] !== 'go on with this message' };
  }
  function userHTML(block) {
    if (block.pending === 'removed' || (isQueued(block) && nestQueued)) return `<div class="queued-slot" hidden></div>`;
    const images = (block.images || []).map(src => pictureHTML(src, 'thumb', 'pasted image')).join('');
    // A prompt just sent looks like any other prompt; its record replaces it in place when it lands.
    const state = isQueued(block) ? `<div class="pending queued"><span class="dot pulse"></span>Queued · ${queueHint()}</div>` : '';
    const said = asked(block.text);
    // Not right below the line that says the same.
    const told = blocksNow.slice(0, block.id).findLast(b => b.kind === 'note' || b.pending !== 'removed');
    const handed = said.from && !switchNote.test(told?.kind === 'note' ? told.text : '') ? `<div class="handed" title="The agent reads the conversation so far first">${said.again ? 'Carries on' : 'Continues'} from ${esc(said.from)}</div>` : '';
    return `<div class="user${block.pending && block.pending !== 'sent' ? ' is-pending' : ''}">${handed}` +
      `${images ? `<div class="thumbs">${images}</div>` : ''}` +
      `<div class="bubble">${esc(said.text)}</div>${state}<div class="prompt-tools">` +
      `${!state && block.time ? `<div class="time">${timeOf(block.time)}</div>` : ''}${promptActions(block.forks, !block.pending, goesBack(block))}</div></div>`;
  }

  // A sent prompt and its saved record share a header. Preserve the bubble,
  // focus and controls when the provider fills in the timestamp or attachments.
  function patchPrompt(head, next) {
    const bubble = head.querySelector('.bubble');
    const text = next.querySelector('.bubble').textContent;
    if (bubble.textContent !== text) { bubble.textContent = text; cutPrompt(head); }
    for (const name of ['thumbs', 'time']) {
      const old = head.querySelector('.' + name), fresh = next.querySelector('.' + name);
      if (old && fresh && old.isEqualNode(fresh)) continue;
      old?.remove();
      if (fresh) (name === 'thumbs' ? head : head.querySelector('.prompt-tools')).prepend(fresh);
    }
    const fork = next.querySelector('[data-act="fork"]');
    if (fork && !head.querySelector('[data-act="fork"]')) head.querySelector('[data-act="reuse"]').before(fork);
    const back = next.querySelector('.go-back');
    if (back && !head.querySelector('.go-back')) head.querySelector('.actions').prepend(back);
    return head;
  }

  // A message of one's own shows its first lines, and the rest when asked: a pasted log pushed the
  // answer screens away. Counted, not measured: a line has no room for more letters than this, so
  // what is long here has more lines than it shows, however wide the window gets.
  function isLong(text) {
    const room = document.body.matches('.chat, .width-narrow, .width-wide') ? 150 : 400;
    return text.split('\n').reduce((lines, line) => lines + Math.ceil((line.length || 1) / room), 0) > 24;
  }
  function cutPrompt(node) {
    const bubble = node.querySelector('.bubble'), long = isLong(bubble.textContent), open = openPrompts.has(node.blockID);
    let button = node.querySelector(':scope > .show-all');
    if (long && !button) bubble.after(button = el('<button type="button" class="show-all"></button>'));
    else if (!long) button?.remove();
    node.classList.toggle('cut', long && !open);
    if (long) button.textContent = open ? 'Show less' : 'Show all';
  }

  function thinkingHTML(block, label) {
    const open = openThoughts.has(block.id);
    const words = block.text.split(/\s+/).length;
    return `<div class="thinking${open ? ' open' : ''}" data-think="${block.id}"><div class="head"${pressable('thought', open)} aria-label="${label || 'Thinking'}">${open ? '▾' : '▸'} ${label || 'Thinking'} <span class="count">${words} words</span></div>${open ? `<div class="body">${markdown(block.text)}</div>` : ''}</div>`;
  }

  const actionLabels = { login: 'Sign in', logout: 'Sign out', reconnect: 'Reconnect', retry: 'Try again', enable: 'Turn on', disable: 'Turn off', remove: 'Remove', uninstall: 'Uninstall', restart: 'Restart session', reconsider: 'Ask again' };
  // Asked once more: these take something away, or end what runs.
  const actionQuestions = { remove: 'Remove?', uninstall: 'Uninstall?', restart: 'Restart this session?', reconsider: 'Restart this session?' };
  const actionLeads = new Set(['login', 'retry', 'enable', 'restart', 'reconsider']);
  // By what a row is, not by its place: the rows change places when one connects.
  const rowKey = (id, r) => JSON.stringify([id, r.name, r.arg, r.detail]);
  function infoHTML(block) {
    const info = block.info || {};
    const rows = (info.rows || []).map((r, i) => {
      const dot = `<span class="dot ${['on', 'off', 'bad', 'busy', 'ask'].includes(r.state) ? r.state : 'none'}"></span>`;
      const key = rowKey(block.id, r);
      const pending = (r.actions || []).includes(confirming.get(key)) && confirming.get(key);
      let actions = '';
      if (pending) {
        actions = `<span class="row-actions confirm">${esc(actionQuestions[pending])} <button type="button" data-confirm="yes">Yes</button><button type="button" data-confirm="no" data-key="${esc(`${key} ${pending}`)}">No</button></span>`;
      } else if ((r.actions || []).length) {
        // What helps now always shows; the others come with the mouse or the keyboard.
        // One that works needs nothing.
        const lead = r.state !== 'on' && (actionLeads.has(r.actions[0]) || r.state === 'ask') ? 1 : 0;
        const buttons = r.actions.map((a, n) => `<button type="button"${n < lead ? ' class="lead"' : ''} data-action="${esc(a)}" data-key="${esc(`${key} ${a}`)}">${esc(actionLabels[a] || a)}</button>`);
        const rest = buttons.slice(lead);
        actions = `<span class="row-actions">${rest.length ? `<span class="rest">${rest.join('')}</span>` : ''}${lead ? buttons[0] : ''}</span>`;
      }
      // A rule is what its row is about, and whether it allows or refuses is how it is.
      const rule = info.kind === 'permissions' && r.arg;
      const how = rule ? { allow: 'Allowed', deny: 'Denied', ask: 'Asks first' }[r.name] || r.name : r.status, detail = rule ? '' : r.detail;
      const about = (how ? `<span class="how ${esc(r.state || '')}" title="${esc(r.advice || how)}">${esc(how)}</span>` : '') +
        (detail ? `<span class="detail${['mcp', 'hooks'].includes(info.kind) ? ' code' : ''}" title="${esc(detail)}">${esc(detail)}</span>` : '');
      return `<div class="info-row${actions ? ' has-actions' : ''}" data-i="${i}">${dot}<span class="what"><span class="name" title="${esc(rule ? r.detail : r.name)}">${esc(rule ? r.detail : r.name)}</span>` +
        `${about ? `<span class="about">${about}</span>` : ''}</span><span class="note">${esc(r.note)}</span>${actions}</div>`;
    }).join('');
    let form = '';
    if (info.form && info.opensForm && !askedForms.has(block.id)) { askedForms.add(block.id); openForms.add(block.id); }
    if (info.form && openForms.has(block.id)) {
      if (['mcp', 'codex-mcp', 'gemini-mcp'].includes(info.form)) {
        const gemini = info.form === 'gemini-mcp';
        const codex = info.form === 'codex-mcp';
        form = `<form class="info-form" data-form="mcp-add">` +
          `<input name="name" placeholder="name" required pattern="[A-Za-z0-9_\\-]{1,64}" title="Letters, digits, - and _">` +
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
    return `<div class="info" data-info="${block.id}"><div class="info-head"><span class="title">${esc(info.title || '')}</span><span class="summary">${esc(info.summary || '')}${info.checking ? `${info.summary ? ' · ' : ''}checking…` : ''}</span>${addButton}` +
      `${extra}${info.command ? `<button type="button" class="manage" data-manage="${esc(info.command)}">Manage in terminal ↗</button>` : ''}</div>${form}` +
      `<div class="info-rows">${rows || `<div class="info-empty">${esc(info.empty || 'Nothing set up.')}</div>`}</div></div>`;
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
    // Also as a plain property: the attribute is read for every block each time a turn is drawn.
    node.dataset.id = node.blockID = block.id;
    if (block.kind === 'assistant' || block.kind === 'thinking' || block.kind === 'summary') linkifyPaths(node);
    if (block.kind === 'tools') shrinkShots(node, block);
    if (block.kind === 'user' && !node.hidden) cutPrompt(node);
    return node;
  }

  // The reply being written. In a chat it is built like the finished one, down to the empty line
  // for its details, so nothing moves when that takes its place.
  function liveHTML(text, going) {
    if (chatOn) return `<div class="live assistant"><div class="body">${markdown(text)}</div><div class="foot"></div></div>`;
    return `<div class="live">${markdown(text)}${going ? '<span class="caret"></span>' : ''}</div>`;
  }
  function statusHTML(s) {
    if (!s) return '';
    switch (s.state) {
      case 'sent':
      case 'working': {
        // "Thinking" until the first tool call of the turn; then "Working". Dots grow and reset.
        const last = blocksNow.findLast((b) => !b.pending || b.pending === 'sent');
        const doing = s.detail || (chatOn && s.state === 'working' && !s.sending ? currentStep() : '');
        const verb = s.state === 'sent' ? 'Sent' : s.sending ? 'Sending' : s.live && !doing ? 'Writing' : last?.kind === 'user' && !doing ? 'Thinking' : 'Working';
        return `<div class="status ${s.state}"><span class="dot pulse"></span><div class="grow"><div class="title"><span>${verb}<span class="dots" aria-hidden="true"><i>.</i><i>.</i><i>.</i></span></span><span class="elapsed" data-since="${s.since || ''}"></span></div>${doing ? `<div class="detail">${esc(doing)}</div>` : ''}${s.live ? liveHTML(s.live, true) : ''}</div></div>`;
      }
      case 'done': {
        const worked = (s.workedFor ? `<span class="worked">· worked for ${esc(s.workedFor)}</span>` : '')
          + (s.detail ? `<span class="still">Still running: ${esc(s.detail)}</span>` : '');
        // The reply read off the screen, until its record arrives and takes its place.
        if (s.live) return `<div class="status done"><span class="dot" style="background: var(--green); margin-top: 5px"></span><div class="grow"><div class="title"><span>Done</span>${worked}</div>${liveHTML(s.live)}</div></div>`;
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
      // The turn is over before the record of its reply is here: the reply stays as it is.
      const was = cur.querySelector(':scope > .grow > .live'), is = next.querySelector(':scope > .grow > .live');
      if (cur.classList.contains('working') && next.classList.contains('done') && was && is) {
        cur.classList.replace('working', 'done');
        cur.querySelector(':scope > .dot').replaceWith(next.querySelector(':scope > .dot'));
        for (const node of Array.from(was.parentNode.children)) if (node !== was) node.remove();
        was.before(next.querySelector(':scope > .grow > .title'));
        if (was.innerHTML !== is.innerHTML) was.innerHTML = is.innerHTML;
        return true;
      }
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
    // The only clock on the page: looked for where it is, not in the whole conversation.
    const clock = statusEl?.querySelector('.elapsed[data-since]'), since = Number(clock?.dataset.since);
    if (since) clock.textContent = duration((Date.now() - since) / 1000);
  }

  // MARK: Render. Keyed: only blocks whose data changed are rebuilt.
  let noteTop = null, emptyEl = null;   // the line above a conversation cut short, and what an empty one says
  let summaryEl = null, summaryNow = '', statusNow = '', providerStatus = null, going = false;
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
        // One state after another stands where the last one stood, without a blink between them.
        statusEl?.remove();
        statusEl = next;
        if (next) list.appendChild(next);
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
    if (payload.pictures) { if (payload.session === sessionID) takePictures(payload.pictures); return; }
    const switched = payload.session && payload.session !== sessionID;
    if (switched) { keep(); switchSession(payload.session); stamp = null; }
    if (payload.stamp) { stamp = payload.stamp; around = { ...payload, blocks: undefined }; }
    const stick = switched ? false : following();
    // Whoever sends a message wants to see it, wherever they were reading.
    const sentNow = !switched && !!payload.blocks && !payload.blocks.full
      && payload.blocks.blocks.some(b => b.kind === 'user' && b.pending === 'sent' && !cache.has(b.id));
    const reading = switched || stick || sentNow || payload.blocks?.full ? null : whatIsRead();
    const tall = switched || payload.blocks?.full ? 0 : list.offsetHeight + held;
    if (tall) tail.style.height = held + 112 + 'px';
    going = !!payload.going;
    document.body.classList.toggle('going', going);
    if (payload.status) queueReadsMidTurn = !!payload.status.readsMidTurn;
    agentName = payload.agentName || ''; agentKind = payload.agent || '';
    const update = payload.blocks;
    const blocksChanged = !!update;
    const changedIds = new Set();
    if (blocksChanged) {
      if (update.full) {
        blocksNow = []; cache.forEach(entry => entry.el.remove()); cache.clear(); turnsDrawn.clear();
        pendingBuild = []; pendingSet.clear(); coming.clear(); clearTimeout(buildTimer); buildTimer = null;
      }
      // The older ones of a phone's chat are still on their way.
      for (let id = 0; update.full && id < (update.from || 0); id++) { blocksNow[id] = { id, kind: 'note', text: '', rev: -1 }; pendingSet.add(id); coming.add(id); }
      for (const block of update.blocks) { blocksNow[block.id] = putPictures(block); changedIds.add(block.id); }
      // Here they are. They are drawn above the others bit by bit, as those of any long chat.
      if (!update.full && coming.size) {
        for (const { id } of update.blocks) if (coming.delete(id)) { pendingBuild.push(id); changedIds.delete(id); }
        pendingBuild.sort((a, b) => a - b);
      }
      if (update.full && update.blocks.length > eagerCount + 30) {
        for (const block of update.blocks.slice(0, -eagerCount)) { pendingBuild.push(block.id); pendingSet.add(block.id); changedIds.delete(block.id); }
      }
      if (blocksNow.length > update.total) {
        blocksNow.length = update.total;
        for (const [id, entry] of cache) if (id >= update.total) { entry.el.remove(); cache.delete(id); }
      }
      // Gaps can't happen (ids are positions), but a hole would break ordering below.
      for (let i = 0; i < blocksNow.length; i++) if (!blocksNow[i]) { blocksNow[i] = { id: i, kind: 'note', text: '', rev: 0 }; changedIds.add(i); }
    }
    const blocks = blocksNow;
    // Queued prompts leave the stream for the compose box and come back; a change redraws them.
    const nestNow = payload.queueElsewhere ?? !!(payload.status && (payload.status.state === 'working' || payload.status.state === 'blocked'));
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
    canCommit = !!payload.commit;
    if (backFrom !== (payload.back ?? null)) {
      backFrom = payload.back ?? null;
      for (const {block, el} of cache.values()) { const back = el.querySelector('.go-back'); if (back) back.hidden = !goesBack(block); }
    }
    leaving = payload.leaving ?? null;
    blocksNow = blocks;
    const stale = blocksChanged || agentsChanged || gitChanged || changedIds.size > 0;
    if (!payload.truncated && noteTop) { noteTop.remove(); noteTop = null; }
    if (payload.truncated && !noteTop) {
      noteTop = el(`<div class="note note-top">The start of this conversation isn’t shown</div>`);
      list.insertBefore(noteTop, summaryEl ? summaryEl.nextSibling : list.firstChild);
    }
    const emptyNow = !blocks.length && payload.notice ? payload.notice : '';
    if (emptyEl && emptyEl.dataset.notice !== emptyNow) { emptyEl.remove(); emptyEl = null; }
    if (emptyNow && !emptyEl) {
      list.querySelectorAll('[data-id]').forEach(e => e.remove());
      cache.clear();
      list.appendChild(emptyEl = el(`<div class="empty" data-notice="${esc(emptyNow)}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M4 5.5A2.5 2.5 0 0 1 6.5 3h11A2.5 2.5 0 0 1 20 5.5v8a2.5 2.5 0 0 1-2.5 2.5H9l-4 4v-4h-.5A2.5 2.5 0 0 1 2 13.5"/></svg><div>${esc(payload.notice)}</div></div>`));
    }
    const added = [];
    if (stale) {
      // Only what changed is looked at, not the whole conversation: an agent's step is one block.
      const all = update?.full || agentsChanged || gitChanged;
      let first = Infinity;   // the first block with a new element that has to find its place
      for (const block of all ? blocks : Array.from(changedIds).sort((a, b) => a - b).map(id => blocks[id])) {
        if (!block || pendingSet.has(block.id)) continue;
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
              for (const t of block.tools) if (was.has(t.id) && !t.running) { const el = node.querySelector(`[data-row="${CSS.escape(t.id)}"]`); if (el) { el.classList.add('just-done'); el.addEventListener('animationend', () => el.classList.remove('just-done'), { once: true }); } }
            }
            if (cardsOn && entry.block.kind === block.kind && block.kind === 'assistant' && entry.block.plan === block.plan) {
              // Keep the measured body and the copy button stable as text streams.
              const old = entry.el;
              old.querySelector('.body').replaceChildren(...node.querySelector('.body').childNodes);
              if (old.lastElementChild.innerHTML !== node.lastElementChild.innerHTML) old.lastElementChild.replaceWith(node.lastElementChild);
              node = old;
            } else if (cardsOn && block.kind === 'user' && entry.block.kind === 'user' &&
                       !isQueued(block) && !isQueued(entry.block) && !node.hidden && !entry.el.hidden) {
              node = patchPrompt(entry.el, node);
            } else {
              swap(entry, node);
            }
          } else {
            // In a chat the reply was on screen while it was written: its record takes its place as it is.
            const written = chatOn && block.kind === 'assistant' && statusEl?.querySelector('.live');
            if (!written && (!update || !update.full)) node.classList.add('enter');
            list.insertBefore(node, statusEl); if (!update?.full) added.push(node);
            first = Math.min(first, block.id);
          }
          entry = { block, rev: block.rev, el: node };
          cache.set(block.id, entry);
        } else if (changedIds.has(block.id)) {
          entry.block = block;
        }
      }
      if (first < Infinity) {
        // Everything above the first new block stands where it stood.
        let at = first, prev = null;
        while (at > 0 && !prev) prev = cache.get(--at)?.el;
        if (prev) at++; else prev = noteTop || summaryEl;
        for (; at < blocks.length; at++) {
          const entry = cache.get(at);
          if (!entry) continue;
          const node = entry.el;
          // A turn's foot sits between two blocks without being one.
          let after = prev ? prev.nextElementSibling : null;
          while (after && after.classList.contains('turn-foot')) after = after.nextElementSibling;
          if (prev ? after !== node : node.parentNode !== list) list.insertBefore(node, prev ? prev.nextElementSibling : list.firstChild);
          prev = node;
        }
      }
      if (pendingBuild.length && !buildTimer) buildTimer = setTimeout(buildPending, 40);
    }
    providerStatus = payload.status || null;
    showStatus(cardStatus(providerStatus, switched), switched);
    decorateTurns();
    markLeaving();
    tick();
    const lost = tall ? tall - list.offsetHeight : 0;
    held = lost > 0 && lost < 60 ? lost : 0;
    tail.style.height = 12 + held + 'px';
    if (reading) keepReading(reading);
    if (blocksChanged && update.full) {
      // Not through requestAnimationFrame: a covered or offscreen page may never get a frame.
      toBottom();
      if (switched && blocks.length) revealSession();
      const session = sessionID, was = moves;
      setTimeout(() => {
        if (session !== sessionID) return;
        // On a busy Mac a search, a scroll or a key can come before this, and it stays there.
        if (moves === was) toBottom();
        post({ type: 'rendered', session });
      }, 0);
    }
    // What comes right after a session is opened belongs to its opening: the end is simply there.
    if (stick && !sentNow && performance.now() - openedAt < 1200) { unseen = 0; toBottom(); }
    else if (stick || sentNow) {
      parted = false; gliding = performance.now() + 600; unseen = 0;
      requestAnimationFrame(() => { if (!parted) toBottom(true); });
    }
    // A step put away with the others is nothing to go down for.
    else unseen += added.filter(node => node.getClientRects().length).length;
    updateJump();
    if (finder.open) finder.refresh(true);
  }

  // While it is asked whether to go back to a message, that one and what follows are quiet.
  let someLeave = false;
  function markLeaving() {
    if (leaving === null && !someLeave) return;
    someLeave = leaving !== null;
    const first = someLeave ? cache.get(leaving)?.el : null;
    let goes = false;
    for (const node of list.children) {
      goes ||= node === first;
      // How it came in is over: its animation would hold it as bright as it was.
      if (goes) node.classList.remove('enter');
      node.classList.toggle('leaving', goes);
    }
  }

  // Scrolled up, the page keeps what is being read in place when something above it folds away.
  function whatIsRead() {
    const found = [];
    for (const node of list.children) {
      if (node.blockID === undefined || !node.offsetHeight) continue;
      const box = node.getBoundingClientRect();
      if (box.top >= window.innerHeight) break;
      if (box.bottom > 0) found.push([node.blockID, box.top]);
    }
    return found;
  }
  function keepReading(found) {
    for (const [id, top] of found) {
      const node = cache.get(id)?.el;
      if (!node?.isConnected || !node.offsetHeight) continue;
      const moved = node.getBoundingClientRect().top - top;
      if (Math.abs(moved) >= 1) window.scrollBy(0, moved);
      return;
    }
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
    else if (finder.open) finder.refresh(true);
  }

  // Puts a block's new element in the place of the one before. An opened output, a diff and a long
  // overview scroll by themselves: each stays where it was, told by the step above it, and at its
  // end if it was there.
  function swap(entry, node) {
    const boxes = el => Array.from(el.querySelectorAll('.output, .diff, .info-rows'), box => [box.previousElementSibling?.dataset.row, box]);
    const were = boxes(entry.el).filter(([, box]) => box.scrollTop)
      .map(([row, box]) => [row, box.scrollTop, box.scrollTop + box.clientHeight >= box.scrollHeight - 2]);
    // What has the keyboard keeps it, but not what the mouse is just being pressed on. With the
    // message box in front this would take it from there.
    const at = document.activeElement, key = document.hasFocus() && entry.el.contains(at) && at.matches(':focus-visible') && at.dataset.key;
    // A list that changes keeps the form that is being filled in, and the cursor in it.
    const form = entry.el.querySelector('form.info-form'), fresh = form && node.querySelector('form.info-form');
    const field = form && form.contains(at) && at.name, cursor = field && at.matches('input') ? [at.selectionStart, at.selectionEnd] : null;
    entry.el.replaceWith(node);
    entry.el = node;
    if (fresh) fresh.replaceWith(form);
    if (fresh && field) { form.elements[field].focus({ preventScroll: true }); if (cursor) form.elements[field].setSelectionRange(...cursor); }
    const now = new Map(were.length ? boxes(node) : []);
    for (const [row, top, atEnd] of were) if (now.has(row)) now.get(row).scrollTop = atEnd ? now.get(row).scrollHeight : top;
    if (key) node.querySelector(`[data-key="${CSS.escape(key)}"]`)?.focus({ preventScroll: true });
  }

  function rerender(blockId) {
    const entry = cache.get(blockId);
    if (!entry) return;
    swap(entry, build(entry.block));
    decorateTurns();
    if (finder.open) finder.refresh(true);
  }

  // MARK: Turn cards. A request and everything up to the next one are drawn as one card: the
  // request is its header, and a foot says what the turn took and changed. The blocks stay
  // flat children of the list, as the rest of this page expects; classes join them up.
  let cardsOn = false;
  // Chat draws the same turns without the card: the request is a bubble, the agent's name and
  // time stand above its answer, and the older turns wait behind one line.
  let chatOn = false, agentName = '', agentKind = '';
  let openTurns = new Set(), closedTurns = new Set(), openSteps = new Set();
  let readingMode = '';
  const turnFeet = new Map();   // the request's block id -> its foot
  const turnMarks = ['turn-head', 'turn-mid', 'turn-end', 'turn-live', 'turn-folded', 'turn-worked', 'turn-early', 'steps-hidden'];
  // From Resources/icons; the page's policy loads no pictures of its own.
  const marks = {
    claude: 'm4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z',
    codex: 'M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z',
    gemini: 'M12 1.5c.7 6 4.5 9.8 10.5 10.5-6 .7-9.8 4.5-10.5 10.5-.7-6-4.5-9.8-10.5-10.5C7.5 11.3 11.3 7.5 12 1.5z',
  };
  const chevron = '<svg class="chevron" viewBox="0 0 16 16" aria-hidden="true"><path d="m4.5 6.5 3.5 3.5 3.5-3.5"/></svg>';
  const fileIcon = '<svg class="file-icon" viewBox="0 0 16 16" aria-hidden="true"><path d="M4 2h5l3 3v9H4zM9 2v3h3"/></svg>';
  const earlier = el('<button class="earlier" type="button" hidden></button>');
  list.before(earlier);
  earlier.addEventListener('click', () => {
    const s = sessionState(sessionID);
    s.earlier = !s.earlier;
    // Closing puts the turns opened from the list away with it.
    if (!s.earlier) openTurns.clear();
    decorateTurns();
  });

  // The lines test runners sum up with. Nothing else counts: not a command that went well, not
  // the agent's own words, not a line that happens to say "2 failed".
  const testLines = [
    /^[ \t]*Tests:?[ \t]+\d+ (?:failed|passed|skipped|todo|pending|total)\b.*/,                // Vitest, Jest: the line on tests, not on files
    /^(?:=+ )?(?:\d+ [a-z]+, )*\d+ (?:passed|failed|errors?)\b.* in \d[\d.]*s\b.*/,           // pytest
    /^test result: \w+\. \d+ passed; .*/,                                                     // cargo
    /^(?:ok|FAILED) \| \d+ passed\b.*/,                                                       // Deno
    /^[ \t]+\d+ (?:passed|failed)(?: \([\d.]+m?s\))?[ \t]*$/,                                 // Playwright
    /^[ \t]+\d+ (?:passing|failing)\b.*/,                                                     // Mocha, Cypress
    /^[#ℹ] (?:pass|fail) \d+$/,                                                               // node --test
    /^[ \t]*\d+ (?:pass|fail)$/,                                                              // Bun
    /^\d+ (?:examples?|runs|tests), .*\b\d+ failures?\b.*/,                                   // RSpec, minitest
    /^(?:OK \(\d+ tests?, .*|Tests: \d+, Assertions: .*)/,                                    // PHPUnit
    /^(?:Passed|Failed)!\s+- Failed:.*/,                                                      // dotnet
    /^\W*Test run with \d+ tests?\b.*? (?:passed|failed) after .*/,                           // Swift Testing
  ];
  const testLine = new RegExp(testLines.map(line => `(?:${line.source})`).join('|'), 'gm');
  function tally(line) {
    const sum = pattern => [...line.matchAll(pattern)].reduce((n, m) => n + +(m[1] || m[2]), 0);
    const failed = sum(/(\d+) (?:fail(?:ed|ing|ures?)?|errors?|issues?)\b|\b(?:fail(?:ed|ures?)?|errors?):? +(\d+)/gi);
    const said = sum(/(\d+) pass(?:ed|ing)?\b|\bpass(?:ed)?:? +(\d+)/gi);
    const all = /(\d+) (?:tests?|examples?|runs)\b|^Tests: (\d+)/.exec(line);
    return [said || (all ? Math.max(0, +(all[1] || all[2]) - failed) : 0), failed];
  }
  function testResult(row) {
    if (!/^(Bash|Shell|exec_command|Run)$/i.test(row.name) || row.running) return '';
    const text = (row.output || row.result || '').replace(/\x1b\[[0-9;]*m/g, '');
    // XCTest repeats each count for nested suites. SwiftPM may also run
    // several test bundles in one command. Only add their top-level results.
    const suites = text.includes("Test Suite 'All tests'");
    const summary = /Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?/gi;
    const bundles = suites
      ? [...text.matchAll(/Test Suite 'All tests' (?:passed|failed).*\r?\n[ \t]*(Executed [^\r\n]+)/gi)].flatMap(m => [...m[1].matchAll(summary)])
      : [...text.matchAll(summary)].slice(-1);
    const results = bundles.map(m => [m[1] - (m[2] || 0) - m[3], +m[3]]).concat(suites ? [] : [...text.matchAll(testLine)].map(m => tally(m[0])));
    const [passed, failed] = results.reduce((a, b) => [a[0] + b[0], a[1] + b[1]], [0, 0]);
    const tests = n => `${n} test${n === 1 ? '' : 's'}`;
    if (failed) return `<span class="test-fail">${tests(failed)} failed</span>`;
    if (/Test Suite 'All tests' failed|^\*\* TEST FAILED \*\*|^--- FAIL: /m.test(text)) return '<span class="test-fail">Tests failed</span>';
    // Ended badly, or before every bundle was done: nothing is known for sure.
    if (row.isError || suites && bundles.length < (text.match(/Test Suite 'All tests' started/g) || []).length) return '';
    return passed > 0 ? `<span class="test-pass"><i>✓</i> ${tests(passed)} passed</span>` : '';
  }
  function lastReal() {
    let node = list.lastElementChild;
    while (node && node.classList.contains('turn-foot')) node = node.previousElementSibling;
    return node;
  }
  function baseName(path) { return path.split('/').pop(); }
  // Writes what stands in an element anew. A button in it that has the keyboard keeps it.
  function fill(node, html) {
    if (node.dataset.html === html) return;
    const at = document.hasFocus() ? Array.from(node.querySelectorAll('button')).indexOf(document.activeElement) : -1;
    node.innerHTML = html; node.dataset.html = html;
    node.querySelectorAll('button')[at]?.focus({ preventScroll: true });
  }
  function showTurnAgents(head, children) {
    // Kept on the request itself: this is asked of every turn each time one is drawn.
    let row = head.agentRow?.parentNode === head ? head.agentRow : null;
    if (!children.length) { row?.remove(); return; }
    if (!row) { row = head.agentRow = el('<div class="turn-agents"></div>'); head.appendChild(row); }
    const html = children.map(agent => {
      const status = agent.blocked ? 'waiting' : agent.finished ? 'finished' : 'running';
      return `<button type="button" data-agent="${esc(agent.id)}" class="${status}" title="Open agent activity">
        <span class="dot"></span><span class="agent-name">${esc(agent.description)}</span>
        <span class="agent-state">${esc(agent.activity)} ↗</span></button>`;
    }).join('');
    fill(row, html);
  }
  // Whose turn it was: the agent named by the next switch after it, or else the one there is now.
  let switches = [];   // the notes that name a switch, oldest first: [block id, the agent before it]
  function agentOf(id) {
    const name = switches.find(([at]) => at >= id)?.[1];
    return name ? { name, kind: name.split(' ')[0].toLowerCase() } : { name: agentName, kind: agentKind };
  }
  // What a block adds to its turn's line: steps, files, tests. A block that changes comes as a new
  // object, so what was counted once holds for as long as the block is there.
  const blockWork = new WeakMap();
  function workOf(block) {
    let work = blockWork.get(block);
    if (work) return work;
    work = { steps: 0, failed: 0, tests: '', worked: '', files: [] };
    if (block.kind === 'tools') for (const row of (block.tools || [])) {
      work.steps++;
      if (broke(row)) work.failed++;
      work.tests = testResult(row) || work.tests;
      if (row.isError || (row.name === 'edit' && !row.result)) continue;
      if (editTools.has(row.name) && row.path && (row.old != null || row.new != null || row.unified != null)) {
        const [add, del] = diffCounts(row);
        work.files.push([row.path, add, del]);
      }
    }
    work.worked = block.worked || block.kind === 'note' && /^Worked for (.+)$/.exec(block.text || '')?.[1] || '';
    blockWork.set(block, work);
    return work;
  }
  // The finished turns as they were last drawn. Only the last turn changes while an agent works:
  // going through all the others for every step made a long conversation slower the longer it got.
  const turnsDrawn = new Map();
  const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);
  // Who answers, above the answer. It is part of the request's own element, as the agents are,
  // so the list still holds nothing but blocks and feet. While the agent works, the line at the end
  // leads to its steps; while it waits for permission there is no such line, and this one does.
  function showLead(turn, who, live, behind, steps, thoughts, failed, worked, expanded) {
    let lead = turn.head.querySelector(':scope > .turn-lead');
    if (!chatOn || turn.nodes.length < 2) { lead?.remove(); return; }
    if (!lead) {
      lead = el('<div class="turn-lead"></div>');
      const row = turn.head.querySelector(':scope > .turn-agents');
      if (row) row.before(lead); else turn.head.appendChild(lead);
    }
    const count = steps ? `${steps} step${steps === 1 ? '' : 's'}` : '';
    const text = worked ? 'worked for ' + worked : count || (thoughts ? 'thought about it' : '');
    const title = [count, failed ? `${failed} failed` : ''].filter(Boolean).join(', ');
    const mark = marks[who.kind] ? `<span class="agent-mark ${who.kind}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="${marks[who.kind]}"/></svg></span>` : '';
    const html = `${mark}${who.name ? `<span class="agent">${esc(who.name)}</span>` : ''}` + (live && !behind || !text ? ''
      : steps || thoughts ? `<button type="button" class="step-toggle" data-steps="${turn.key}" aria-expanded="${expanded}" title="${expanded ? 'Hide' : 'Show'} the work${title ? ' · ' + title : ''}">${esc(text)}${chevron}</button>`
      : `<span>${esc(text)}</span>`);
    fill(lead, html);
  }
  // The first turn shown in full: the last but one when the conversation is opened. It stays that
  // one from then on. Counted from the end, the turn above went away with every message sent.
  function firstInFull() {
    const s = sessionState(sessionID), known = blocksNow[s.from?.id];
    if (known?.kind !== 'user' || known.text !== s.from.text) {
      const prompts = blocksNow.filter(b => b.kind === 'user' && b.pending !== 'removed' && !isQueued(b));
      s.from = prompts.at(-2) || prompts[0];
    }
    return s.from ? s.from.id : 0;
  }
  // What the agent is doing, for one that doesn't say it itself: the words of its latest step.
  function currentStep() {
    const at = blocksNow.findLastIndex(b => b.kind === 'tools' || b.kind === 'user' && !isQueued(b));
    const rows = blocksNow[at]?.tools || [], row = rows.findLast(r => r.running) || rows.at(-1);
    if (!row) return '';
    const step = stepOf(row, row.detail || '');
    return [step.verb, step.text].filter(Boolean).join(' ');
  }
  // The way to the steps while the agent works, at the end of the line that says what it does.
  function showWork(key, steps, failed, expanded) {
    const grow = statusEl?.querySelector(':scope > .grow');
    let button = grow?.querySelector(':scope > .step-toggle');
    if (!grow || !chatOn || !steps) { button?.remove(); return; }
    if (!button) {
      button = el('<button type="button" class="step-toggle"></button>');
      const text = grow.querySelector(':scope > .live');
      if (text) text.before(button); else grow.appendChild(button);
    }
    button.dataset.steps = key;
    button.title = `${expanded ? 'Hide' : 'Show'} the work${failed ? ` · ${failed} failed` : ''}`;
    button.setAttribute('aria-expanded', String(expanded));
    const html = `${steps} step${steps === 1 ? '' : 's'}${chevron}`;
    if (button.dataset.html !== html) { button.innerHTML = html; button.dataset.html = html; }
  }
  function decorateTurns() {
    requestAnimationFrame(() => queuePin());
    if (!chatOn) earlier.hidden = true;
    if (!cardsOn) {
      watchStream([]);
      if (!turnFeet.size && !list.querySelector('.turn-head')) return;
      Array.from(list.children).forEach(k => { k.classList.remove(...turnMarks); delete k.dataset.sum; });
      list.querySelectorAll('.turn-agents, .turn-lead').forEach(row => row.remove());
      for (const foot of turnFeet.values()) foot.remove();
      turnFeet.clear();
      turnsDrawn.clear();
      return;
    }
    switches = [];
    for (const b of blocksNow) {
      const name = b.kind === 'note' && switchNote.exec(b.text)?.[1];
      if (name) switches.push([b.id, name]);
    }
    const turns = [], loose = [];
    let cur = null;
    // From the blocks and not from the page: reading every element back was most of the work.
    const plain = node => { node.classList.remove(...turnMarks); delete node.dataset.sum; };
    for (const block of blocksNow) {
      const node = cache.get(block.id)?.el;
      if (!node) continue;
      if (block.kind === 'user' && !node.hidden) { cur = { key: block.id, head: node, nodes: [node], blocks: [block] }; turns.push(cur); }
      else if (cur) { cur.nodes.push(node); cur.blocks.push(block); }
      else { plain(node); loose.push(node); }
    }
    if (statusEl?.parentNode === list) { if (cur) cur.nodes.push(statusEl); else plain(statusEl); }
    const listed = chatOn && !!sessionState(sessionID).earlier;
    let foldedCount = 0;
    const kept = new Set(), from = firstInFull();
    const tail = turns[turns.length - 1];
    const reply = tail?.nodes.findLast(node => node.classList.contains('assistant'));
    watchStream([reply?.querySelector('.body'), statusEl?.querySelector('.live')]);
    const children = new Map(agents.map(a => [a.id, a]));
    // Claude identifies the delegated task by its agent's ID or description, Gemini by tool-call ID.
    // Prefer the latest turn that started the agent or sent it on with a message.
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
      if (last) for (const agent of children.values()) if (!agent.finished && agent.fresh) attached.push(agent);
      showTurnAgents(turn.head, attached);
      // The app says when a turn goes on: while it waits for permission no status shows here.
      const live = last && (going || !!statusEl && statusEl.parentNode === list && /\b(working|blocked)\b/.test(statusEl.className));
      // Waiting for permission: the card for it is the app's, the change it is about shows here.
      const asking = live && !statusEl?.matches('.working,.sent');
      // The latest turns show in full; older ones fold to their header until opened.
      const folded = !live && (closedTurns.has(turn.key) || (!openTurns.has(turn.key) && turn.key < from));
      if (folded) foldedCount++;
      const who = agentOf(turn.key), expanded = openSteps.has(turn.key);
      const drawn = turnsDrawn.get(turn.key);
      const now = { nodes: turn.nodes, blocks: turn.blocks, how: [folded, expanded, listed, chatOn, readingMode, who.name, who.kind].join() };
      if (!last && drawn?.how === now.how && same(drawn.nodes, now.nodes) && same(drawn.blocks, now.blocks)
          && (!drawn.foot || turn.nodes.at(-1).nextElementSibling === drawn.foot)) {
        if (drawn.foot) kept.add(turn.key);
        return;
      }
      // Rows that show whether or not the steps are open.
      const stands = row => row.questions?.length || row.name === 'ExitPlanMode' || asking && changing(row);
      let steps = 0, behind = 0, thoughts = 0, failed = 0, worked = '', tests = '', reply = null;
      const files = new Map();
      for (const b of turn.blocks) {
        if (b.kind === 'assistant' && b.text) reply = b.id;
        if (b.kind === 'thinking') thoughts++;
        const work = workOf(b);
        steps += work.steps; failed += work.failed;
        if (asking && !b.tools?.some(stands)) behind += work.steps;
        tests = work.tests || tests; worked = work.worked || worked;
        for (const [path, add, del] of work.files) {
          const sum = files.get(path) || [0, 0];
          files.set(path, [sum[0] + add, sum[1] + del]);
        }
      }
      if (chatOn && last && !worked && providerStatus?.state === 'done') worked = providerStatus.workedFor || '';
      const bits = [];
      showLead(turn, who, live, behind, steps, thoughts, failed, worked, expanded);
      if (last) showWork(turn.key, live ? steps : 0, failed, expanded);
      if (!live) {
        if (steps && !chatOn) bits.push(`<button class="step-toggle" data-steps="${turn.key}" aria-expanded="${expanded}">${expanded ? '▾' : '▸'} ${steps} step${steps === 1 ? '' : 's'}${worked ? ' · ' + esc(worked) : ''}</button>`);
        else if (worked && !chatOn) bits.push(`<span>${esc(worked)}</span>`);
        if (tests) bits.push(tests);
        if (files.size) {
          let added = 0, removed = 0;
          for (const [a, d] of files.values()) { added += a; removed += d; }
          bits.push(`<button class="turn-files" data-review-turn="${turn.key}" title="Show the recorded edits for this turn">${chatOn ? fileIcon : ''}${files.size} file${files.size === 1 ? '' : 's'} <span class="add">+${added}</span>${chatOn && !removed ? '' : `<span class="del">−${removed}</span>`}${chatOn ? '' : ' ↗'}</button>`);
        }
        if (last && canCommit) bits.push('<button class="turn-commit" data-commit title="Commit what this session changed">Commit…</button>');
        if (reply != null && !chatOn) bits.push(`<button class="save-reply" data-save-reply="${reply}" title="Save reply to project notes" aria-label="Save reply to project notes"><svg viewBox="0 0 20 20"><path d="M5 17V4q0-2 2-2h6q2 0 2 2v13l-5-3z"/></svg></button>`);
      }
      const footHTML = bits.join('');
      let foot = turnFeet.get(turn.key);
      if (footHTML) {
        if (!foot) { foot = el('<div class="turn-foot"></div>'); turnFeet.set(turn.key, foot); }
        fill(foot, footHTML);
        const tail = turn.nodes[turn.nodes.length - 1];
        if (tail.nextElementSibling !== foot) tail.after(foot);
        kept.add(turn.key);
      } else if (foot) { foot.remove(); turnFeet.delete(turn.key); foot = null; }
      const all = foot ? turn.nodes.concat([foot]) : turn.nodes;
      // What is visible last closes the card: the header itself when the turn is folded.
      const shown = folded ? [turn.head] : all.filter(n => !n.hidden);
      const end = shown[shown.length - 1];
      for (const node of all) {
        const block = blocksNow[node.blockID];
        node.classList.toggle('turn-head', node === turn.head);
        node.classList.toggle('turn-mid', node !== turn.head);
        node.classList.toggle('turn-end', node === end);
        node.classList.toggle('turn-live', live);
        node.classList.toggle('turn-folded', folded);
        // In a chat a step that failed on the way to an answer is part of the work: the line above it counts it.
        const answered = chatOn && block && reply > block.id;
        // In a chat the steps are away from the start, and the line at the end says which one runs:
        // shown while the agent works, all of them closed at once when it was done.
        const quiet = chatOn && live;
        const away = (!live || quiet) && !expanded, rows = block?.kind === 'tools' ? block.tools || [] : null;
        const put = !!rows && !rows.some(row => stands(row) || !quiet && row.isError && !answered);
        // What a tool made stays in sight, and what was refused.
        const made = put && rows.some(row => refused(row) || row.images?.length && row.name !== 'Read');
        node.classList.toggle('steps-hidden', away && (chatOn && block?.kind === 'thinking' || put && !made));
        node.classList.toggle('only-shots', away && made);
        node.classList.toggle('turn-early', chatOn && folded && !listed);
        node.classList.toggle('turn-worked', !!block && block.kind === 'note' && /^Worked for /.test(block.text || ''));
      }
      const sum = [];
      if (files.size) sum.push(`${files.size} file${files.size === 1 ? '' : 's'}`);
      else if (steps) sum.push(`${steps} step${steps === 1 ? '' : 's'}`);
      if (worked) sum.push(worked);
      turn.head.dataset.sum = folded ? sum.join(' · ') : '';
      if (last) turnsDrawn.delete(turn.key);
      else turnsDrawn.set(turn.key, Object.assign(now, { foot }));
    });
    for (const [key, foot] of turnFeet) if (!kept.has(key)) { foot.remove(); turnFeet.delete(key); }
    if (!chatOn) return;
    // What came before the first request goes away with the turns that followed it.
    for (const node of loose) node.classList.toggle('turn-early', foldedCount > 0 && !listed);
    const waiting = pendingBuild.reduce((n, id) => n + (blocksNow[id]?.kind === 'user' && blocksNow[id].pending !== 'removed' ? 1 : 0), 0);
    const count = foldedCount + waiting;
    earlier.hidden = !count && !(listed && openTurns.size);
    const text = listed ? 'Hide earlier messages' : `${count} earlier message${count === 1 ? '' : 's'}`;
    if (earlier.textContent !== text) earlier.textContent = text;
    earlier.setAttribute('aria-expanded', String(listed));
  }
  // Opens the turn a block belongs to, and its work when the block is part of that.
  function showBlock(id) {
    let key = id;
    while (key >= 0 && (blocksNow[key]?.kind !== 'user' || cache.get(key)?.el.hidden)) key--;
    if (key < 0) return;
    closedTurns.delete(key);
    openTurns.add(key);
    if (/\b(steps-hidden|only-shots)\b/.test(cache.get(id)?.el.className)) openSteps.add(key);
    decorateTurns();
  }

  // MARK: Jump to latest
  const jump = el(`<button class="jump" type="button">↓ Latest</button>`);
  document.body.appendChild(jump);
  jump.addEventListener('click', () => { toBottom(); unseen = 0; updateJump(); });
  let jumpTimer = null;
  function updateJump() {
    // On its way to the end the page needs no way there.
    const glides = performance.now() < gliding;
    if (glides) { clearTimeout(jumpTimer); jumpTimer = setTimeout(updateJump, 700); }
    const show = !glides && !nearBottom() && document.body.scrollHeight > window.innerHeight + 200;
    jump.classList.toggle('show', show);
    const text = unseen > 0 ? `↓ ${unseen} new` : '↓ Latest';
    if (jump.textContent !== text) jump.textContent = text;
  }
  // The message box under the page takes its room from the page as it grows, and gives it back.
  // A view at the end stays as far from it as it was, so the last lines aren't left behind the
  // box; one scrolled up keeps the line at its top.
  let viewWidth = window.innerWidth, viewHeight = window.innerHeight, atEnd = true, fromEnd = 0;
  function noteEnd() {
    // The page has its new size before it hears of it: what counts then is where it was before.
    if (window.innerHeight !== viewHeight || window.innerWidth !== viewWidth) return;
    atEnd = !parted && nearBottom();
    fromEnd = document.body.scrollHeight - window.innerHeight - window.scrollY;
  }
  // Whether new text should be followed.
  function following() {
    // They can be back at the end before the page is told of the scroll that took them there. Not
    // right after they went up: that scroll may still be to come.
    if (performance.now() - movedAt > 400) rejoin();
    if (parted) return false;
    if (performance.now() < gliding) return true;
    return window.innerHeight !== viewHeight || window.innerWidth !== viewWidth ? atEnd : nearBottom();
  }
  // The reader went up, be it by a line: new text no longer moves the page, until they are back
  // at the end. Told by what they did, since the page scrolls by itself too.
  let parted = false;
  let moves = 0, movedAt = -Infinity;   // how often they went up or to a found word, and when last
  const canScroll = () => document.body.scrollHeight - window.innerHeight > 8;
  function part(told) { if (told) { moves++; movedAt = performance.now(); } if (canScroll()) { parted = true; gliding = 0; } }
  function rejoin() { if (parted && window.innerHeight + window.scrollY >= document.body.scrollHeight - 8 && !finder.holds()) parted = false; }
  window.addEventListener('keydown', e => { if (['ArrowUp', 'PageUp', 'Home'].includes(e.key) || (e.key === ' ' && e.shiftKey)) part(true); });
  // The page only ever moves itself up when it gets shorter or its window taller: any other way
  // up is the reader's, with the scroll bar or a found word.
  let lastTop = 0, lastTall = 0;
  window.addEventListener('scroll', () => {
    const tall = document.body.scrollHeight;
    if (performance.now() >= gliding && window.scrollY < lastTop - 1 && tall >= lastTall && window.innerHeight === viewHeight && window.innerWidth === viewWidth) part();
    lastTop = window.scrollY; lastTall = tall;
    rejoin(); noteEnd();
    if (nearBottom()) unseen = 0;
    updateJump();
  }, { passive: true });
  window.addEventListener('wheel', e => {
    if (e.deltaY >= 0) return;
    part(true);
    // It may have been a box in the page that scrolled, not the page.
    setTimeout(() => { rejoin(); noteEnd(); }, 150);
  }, { passive: true });
  // Rows unfold and replies grow without a scroll.
  new ResizeObserver(noteEnd).observe(document.body);
  window.addEventListener('resize', () => {
    const sameWidth = window.innerWidth === viewWidth, glides = performance.now() < gliding;
    viewWidth = window.innerWidth; viewHeight = window.innerHeight;
    if (glides || (atEnd && !sameWidth)) toBottom();
    else if (atEnd) window.scrollTo(0, document.body.scrollHeight - window.innerHeight - fromEnd);
    // A taller window moves the page up by itself. Its scroll is told only now, and isn't the reader's.
    lastTop = window.scrollY; lastTall = document.body.scrollHeight;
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
    // A bubble held over the text it asked for would only cover it.
    if (cardsOn && !chatOn) {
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

  // MARK: Find in the conversation (⌘F).
  const finder = {
    open: false, matches: [], index: -1,
    // The hit one is at, in words that outlast a redraw: its block, and which of the block's hits.
    at: [],
    bar: el(`<div class="find"><input type="text" placeholder="Find in conversation" aria-label="Find"><span class="count"></span><button type="button" data-prev aria-label="Previous">‹</button><button type="button" data-next aria-label="Next">›</button><button type="button" data-close aria-label="Close">✕</button></div>`),
    show() {
      const again = this.open;
      this.open = true; this.bar.classList.add('show'); this.bar.querySelector('input').focus(); this.bar.querySelector('input').select();
      if (!again) this.refresh(true);
    },
    // The keyboard goes back to the message box, where it nearly always is.
    hide() { this.open = false; this.bar.classList.remove('show'); this.clear(); rejoin(); post({ type: 'compose' }); },
    clear() {
      document.querySelectorAll('mark.hit').forEach(m => m.replaceWith(document.createTextNode(m.textContent)));
      list.normalize(); this.matches = []; this.index = -1; this.bar.querySelector('.count').textContent = '';
    },
    // What was said and done counts, not the page's own words around it: Copy, a time, "12 steps".
    searches(node) {
      return node.closest('[data-id], .live') && !node.closest('button, .foot, .prompt-tools, .turn-lead, .turn-worked, .thinking .head, .fold, .changes, .more-output, [data-agent]');
    },
    // `stay`: the page was drawn again. The hit one is at stays the current one, and nothing moves.
    refresh(stay) {
      const q = fold(this.bar.querySelector('input').value.trim()), was = Math.max(0, this.index);
      this.clear();
      if (!q) return;
      const walker = document.createTreeWalker(list, NodeFilter.SHOW_TEXT);
      const nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      for (const node of nodes) {
        const text = node.nodeValue, lower = fold(text);
        let at = lower.indexOf(q);
        if (at < 0 || !this.searches(node.parentElement)) continue;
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
      const [id, nth] = this.at;
      const same = this.matches.indexOf((cache.get(id)?.el || list.querySelector('.live'))?.querySelectorAll('mark.hit')[nth]);
      // In a session just shown none was gone to yet: Return goes to the first one then.
      this.go(stay && !this.at.length ? -1 : Math.min(!stay ? 0 : same < 0 ? was : same, this.matches.length - 1), stay);
    },
    go(i, stay) {
      this.matches.forEach(m => m.classList.remove('current'));
      this.index = i;
      const n = this.matches.length;
      this.bar.querySelector('.count').textContent = !n ? 'No matches' : i < 0 ? `${n} match${n === 1 ? '' : 'es'}` : `${i + 1} of ${n}`;
      if (i < 0) return;
      const hit = this.matches[i], node = hit.closest('[data-id]');
      hit.classList.add('current');
      // The reply being written has no block yet: it will be the next one.
      this.at = [node ? Number(node.dataset.id) : blocksNow.length, Array.from((node || hit.closest('.live')).querySelectorAll('mark.hit')).indexOf(hit)];
      if (stay) return;
      if (cardsOn && node && !hit.getClientRects().length) showBlock(Number(node.dataset.id));
      if (node?.matches('.cut') && hit.getBoundingClientRect().bottom > node.querySelector('.bubble').getBoundingClientRect().bottom - 60) { openPrompts.add(node.blockID); cutPrompt(node); }
      part(true);
      hit.scrollIntoView({ block: 'center' });
    },
    // While the hit one is at is on the screen, the page stays there, also at its end.
    holds() { const box = this.matches[this.index]?.getBoundingClientRect(); return !!box?.height && box.bottom > 0; },
    step(d) { const n = this.matches.length; if (n) this.go((Math.max(this.index, d < 0 ? 0 : -1) + d + n) % n); }
  };
  document.body.appendChild(finder.bar);
  finder.bar.querySelector('input').addEventListener('input', () => finder.refresh());
  finder.bar.querySelector('input').addEventListener('keydown', e => {
    if (e.key === 'Enter') { e.preventDefault(); finder.step(e.shiftKey ? -1 : 1); }
  });
  finder.bar.addEventListener('click', e => {
    if (e.target.closest('[data-prev]')) finder.step(-1);
    if (e.target.closest('[data-next]')) finder.step(1);
    if (e.target.closest('[data-close]')) finder.hide();
  });
  // What Escape leaves first: a picture, a form, the search. False when none of them is open.
  function leave(target) {
    const form = target.closest?.('.info-form');
    if (!viewer.hidden) hidePicture();
    else if (form) form.querySelector('[data-cancel]').click();
    else if (finder.open) finder.hide();
    else return false;
    return true;
  }
  // Tab comes into the page at its first button or its last one, far from what is being read: it
  // goes on to the first one on the screen, so the page doesn't jump. TranscriptPageView says when.
  let tabbing = false;
  list.addEventListener('focusin', e => {
    const top = node => node.getBoundingClientRect().top;
    if (!tabbing || top(e.target) >= 0 && top(e.target) < window.innerHeight) return;
    const all = Array.from(list.querySelectorAll('[tabindex="0"], button')).filter(node => node.getClientRects().length);
    (all.find(node => top(node) >= 0) || all.at(-1)).focus();
  });
  document.addEventListener('keydown', e => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'f') { e.preventDefault(); finder.show(); }
    else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'g') { e.preventDefault(); if (finder.open) finder.step(e.shiftKey ? -1 : 1); }
    // The same press, held a little longer, must not go on to stop the agent.
    else if (e.key === 'Escape') { if (leave(e.target)) e.preventDefault(); else if (!e.repeat) post({ type: 'interrupt' }); }
    else if (['Enter', ' '].includes(e.key) && e.target.matches('[tabindex="0"]')) { e.preventDefault(); if (!e.repeat) e.target.click(); }
    // A letter nothing on the page takes is the next message's.
    else if (/^\S$/u.test(e.key) && !e.metaKey && !e.ctrlKey && viewer.hidden && !finder.open && !e.target.closest('input, select, textarea, button, [role=button]')) {
      e.preventDefault();
      post({ type: 'compose', text: e.key });
    }
  });

  // MARK: Clicks
  function blockOf(target) {
    const node = target.closest('[data-id]');
    if (!node) return null;
    const entry = cache.get(Number(node.dataset.id));
    return entry ? entry.block : null;
  }
  // The press would clear the selection that is to be quoted.
  list.addEventListener('mousedown', e => { if (e.target.closest('[data-quote-reply]')) e.preventDefault(); });
  // A step or a file name the mouse was pressed on has the keyboard now. It gives it up again, so
  // that Space goes on scrolling the page, but the words marked from there on stay marked.
  document.addEventListener('click', e => {
    const at = e.detail && document.activeElement.closest('[tabindex="0"]');
    if (!at) return;
    const marked = window.getSelection(), { anchorNode, anchorOffset, focusNode, focusOffset, isCollapsed } = marked;
    at.blur();
    if (!isCollapsed) marked.setBaseAndExtent(anchorNode, anchorOffset, focusNode, focusOffset);
  }, true);
  list.addEventListener('click', e => {
    const action = e.target.closest('[data-steps],[data-review-turn],[data-save-reply]');
    if (readingMode && action) {
      if (action.dataset.steps != null) {
        const key = Number(action.dataset.steps);
        if (openSteps.has(key)) openSteps.delete(key); else openSteps.add(key);
        decorateTurns();
        // The toggle in a chat stands above the work it opens, so the view is already there.
        if (openSteps.has(key) && !chatOn) cache.get(key)?.el.scrollIntoView({ block: 'start' });
      } else if (action.dataset.reviewTurn != null) {
        post({ type: 'reviewTurn', id: Number(action.dataset.reviewTurn), session: sessionID });
      } else {
        post({ type: 'saveReply', id: Number(action.dataset.saveReply), session: sessionID });
      }
      return;
    }
    // A click on a turn's header folds the turn or opens it; its buttons and a selection don't.
    const head = cardsOn ? e.target.closest('.turn-head') : null;
    if (head && (!chatOn || head.classList.contains('turn-folded')) && !e.target.closest('.actions, button, a, img') && window.getSelection().isCollapsed) {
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
    const whole = e.target.closest('.show-all');
    if (whole) {
      const node = whole.parentElement;
      if (!openPrompts.delete(node.blockID)) openPrompts.add(node.blockID);
      cutPrompt(node);
      // Cut again from its far end, the message comes back into view.
      if (node.matches('.cut')) node.scrollIntoView({ block: 'nearest' });
      return;
    }
    const act = e.target.closest('[data-act]');
    if (act) {
      const block = blockOf(act);
      if (!block) return;
      const words = block.kind === 'user' ? asked(block.text).text : block.text;
      if (act.dataset.act === 'copy') {
        post({ type: 'copy', text: words });
        const icon = act.closest('.prompt-tools');
        if (icon) { act.classList.add('copied'); act.setAttribute('aria-label', 'Copied'); }
        else act.textContent = 'Copied';
        setTimeout(() => {
          if (icon) { act.classList.remove('copied'); act.setAttribute('aria-label', 'Copy prompt'); }
          else act.textContent = 'Copy';
        }, 1200);
      }
      if (act.dataset.act === 'resend') post({ type: 'send', id: block.id, session: sessionID });
      if (act.dataset.act === 'fork') post({ type: 'fork', id: block.id, session: sessionID });
      if (act.dataset.act === 'back') post({ type: 'back', id: block.id, session: sessionID });
      if (act.dataset.act === 'quote') post({ type: 'quote', text: words });
      if (readingMode && act.dataset.act === 'reuse') post({ type: 'reuse', id: block.id, session: sessionID });
      return;
    }
    const quote = e.target.closest('[data-quote-reply]');
    if (quote) {
      const picked = getSelection(), body = quote.closest('.assistant').querySelector('.body');
      const part = body.contains(picked.anchorNode) && body.contains(picked.focusNode) ? picked.toString().trim() : '';
      post({ type: 'quote', text: part || blockOf(quote).text });
      return;
    }
    const path = e.target.closest('[data-path]');
    if (path) { e.preventDefault(); post({ type: 'path', path: path.dataset.path, line: Number(path.dataset.line) }); return; }
    const link = e.target.closest('a[href]');
    if (link) { e.preventDefault(); post({ type: 'open', href: link.getAttribute('href') }); return; }
    const agent = e.target.closest('[data-agent]');
    if (agent) { e.stopPropagation(); post({ type: 'agent', id: agent.dataset.agent, session: sessionID }); return; }
    if (e.target.closest('[data-commit]')) { e.stopPropagation(); post({ type: 'commit', session: sessionID }); return; }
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
      const key = rowKey(hit.blockId, hit.row);
      if (actionQuestions[action]) { confirming.set(key, action); rerender(hit.blockId); return; }
      post(configMessage(hit, action));
      return;
    }
    const confirm = e.target.closest('[data-confirm]');
    if (confirm) {
      const hit = infoRow(confirm);
      if (!hit || !hit.row) return;
      const key = rowKey(hit.blockId, hit.row);
      const action = confirming.get(key);
      confirming.delete(key);
      if (confirm.dataset.confirm === 'yes' && action) post(configMessage(hit, action));
      rerender(hit.blockId);
      return;
    }
    const openPath = e.target.closest('[data-open-path]');
    if (openPath) { e.stopPropagation(); post({ type: 'path', path: openPath.dataset.openPath, line: Number(openPath.dataset.line) }); return; }
    const think = e.target.closest('.thinking .head')?.parentElement;
    if (think) {
      const id = Number(think.dataset.think);
      if (openThoughts.has(id)) openThoughts.delete(id); else openThoughts.add(id);
      rerender(id);
      return;
    }
    const picture = e.target.closest('.shot, img.thumb');
    if (picture) {
      const src = picture.matches('img') ? picture.src : shotSource(picture.dataset.shot, blockOf(picture));
      if (src) showPicture(src, picture.title);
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
      const wasOpen = row.querySelector('.chev')?.dataset.open === 'true';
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
    window.page.setTheme(theme);
    clock24 = theme.clock24;
    const chat = !!(theme.cards && theme.chat);
    const mode = theme.cards ? (theme.readingMode === 'focus' ? 'focus' : 'review') : '';
    if (cardsOn !== !!theme.cards || chatOn !== chat || mode !== readingMode) {
      cardsOn = !!theme.cards;
      chatOn = chat;
      showStatus(cardStatus(providerStatus, false), false);
      readingMode = mode;
      document.body.classList.toggle('cards', cardsOn && !chatOn);
      document.body.classList.toggle('chat', chatOn);
      document.body.classList.toggle('reading', !!mode);
      document.body.classList.toggle('focus-mode', mode === 'focus');
      // A step reads differently in a chat.
      for (const entry of cache.values()) if (entry.block.kind === 'tools') swap(entry, build(entry.block));
      decorateTurns();
      if (finder.open) finder.refresh(true);
    }
    const body = document.body.classList;
    ['width-wide', 'width-narrow', 'compact', 'bubbles-outline', 'bubbles-plain', 'no-times'].forEach(c => body.remove(c));
    if (theme.width === 'wide' || theme.width === 'narrow') body.add('width-' + theme.width);
    if (theme.density === 'compact') body.add('compact');
    if (theme.bubbles === 'outline' || theme.bubbles === 'plain') body.add('bubbles-' + theme.bubbles);
    if (theme.timestamps === false) body.add('no-times');
    for (const {block, el} of cache.values()) if (block.kind === 'user' && !el.hidden) cutPrompt(el);
  }

  setInterval(tick, 1000);
  // Session and block IDs are checked on both sides of the reused WebKit page.
  // Older blocks are built in batches. The caller can retry until the node exists.
  function reveal(id, session) {
    const node = cache.get(id)?.el;
    if (session !== sessionID || !node?.isConnected || node.hidden) return false;
    if (cardsOn) showBlock(id);
    if (!node.getClientRects().length) return false;
    node.scrollIntoView({block:'center', behavior:'instant'});
    if (!reducedMotion.matches) node.animate(
      {backgroundColor:['rgba(88,198,162,.24)', 'transparent']}, {duration:1300, easing:'ease-out'});
    return true;
  }
  window.omux = { render, has, reopen, setTheme, reveal, find: () => finder.show(), tab: on => { tabbing = on; } };
  post({ type: 'ready' });
})();
