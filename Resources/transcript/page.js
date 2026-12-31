// What the chat's page and a document's page share: the way to Swift, escaping, code with its
// colours, the theme, and the lock on Markdown. Both draw text that agents, tools and cloned
// projects wrote, so what it may turn into is decided once, here.
window.page = (function () {
  'use strict';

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
  // For looking things up whatever their case. It keeps the length, so a place in what it
  // returns is the same place in the text: "İ" in lower case alone is two characters.
  function fold(text) {
    return text.replace(/[A-Z\s]|[^\x00-\x7f]/g, c => /\s/.test(c) ? ' ' : c.toLowerCase()[0]);
  }

  // marked makes four spaces of a tab in a list. In code there it stays one: a Makefile needs it.
  const keepTabs = text => text.replace(/^( +(`{3,}|~{3,})[^\n]*\n)([^]*?)(^ *\2|(?![^]))/gm, (all, open, fence, code, end) => open + code.replace(/\t/g, '\uFDD0') + end);

  // The button carries a word no writer can know. One that came along in a file could look the same
  // and copy something else than what is shown.
  const own = Math.random().toString(36).slice(2);
  function codeBlock(token) {
    const lang = (token.lang || '').trim().split(/\s+/)[0], text = token.text.replace(/\uFDD0/g, '\t');
    const body = lang && hljs.getLanguage(lang) ? hljs.highlight(text, { language: lang }).value : esc(text);
    return `<pre><button class="copy" type="button" value="${own}">Copy</button><code class="hljs${lang ? ' language-' + esc(lang) : ''}">${body}</code></pre>`;
  }

  // Pictures inside the text are data URLs. The string lands in an attribute, and its writer can
  // be anyone, so anything that isn't exactly such a URL isn't drawn.
  const pictureURL = /^data:image\/(?:png|jpeg|gif|webp);base64,[A-Za-z0-9+/]+={0,2}$/;
  // The classes highlight.js writes: hljs-keyword, language-xml, function_.
  const codeClass = /^(?:hljs[\w-]*|language-[\w+#.-]+|\w+_)$/;

  // Where marked reads something else than GitHub does: `false` leaves it to marked, nothing says
  // it isn't that.
  const tokenizer = {
    // "~5 min (~300 MB)" says about, twice. Only ~~this~~ is struck through.
    del: src => src.startsWith('~~') ? false : undefined,
    inlineText(src) {
      const about = /^~+(?=`)/.exec(src);
      return about ? { type: 'text', raw: about[0], text: about[0] } : false;
    },
    // react@18.2.0 is a version, not an address. In [https://example.com] the bracket isn't part of it.
    url(src) {
      const at = /^[\w.+-]+@[\w-]+(?:\.[\w-]+)+/.exec(src), inner = /^[^\s[\]]+(?=\])/.exec(src);
      if (at && /[^a-z]$/i.test(at[0])) return { type: 'text', raw: at[0], text: at[0] };
      return inner ? marked.Tokenizer.prototype.url.call(this, inner[0]) : false;
    },
    // What is in code neither opens nor closes bold: marked loses count after `C:\` and `` ``` ``.
    emStrong(src, masked, before) {
      if (!/^[*_]/.test(src)) return;
      const own = src.replace(/\\[!-/:-@[-`{-~]|(`+)(?!`)[^]*?[^`]\1(?!`)|`[^`]`(?!`)|<[^<>]*>|\[[^[\]]*?\]\((?:\\.|[^\\()]|\((?:\\.|[^\\()])*\))*\)/g,
        all => all[0] === '\\' ? '++' : '[' + 'a'.repeat(all.length - 2) + ']');
      return marked.Tokenizer.prototype.emStrong.call(this, src, own, before);
    }
  };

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
    // What is left with a colon in front of any folder is an address: tel:12, but not a.swift:12.
    path = path.replace(/(?<=[./][^:]*):\d+(?::\d+)?$/, '');
    if (!path || path.startsWith('//') || /[\\\x00-\x1f\x7f]/.test(path) || /^[^/]*:/.test(path)) return null;
    return path;
  }

  // The line named along with a file, as compilers, agents and GitHub's links do: a.swift:12, a.swift#L12.
  function lineOf(path) {
    const named = /(?::(\d+)(?::\d+)?|#L(\d+)(?:C\d+)?(?:-L?\d+(?:C\d+)?)?)$/.exec(path);
    return named ? Number(named[1] || named[2]) : 0;
  }

  // Text becomes elements only through here. An element that got past could carry the attributes
  // the pages' own clicks listen for (data-manage, a form of class info-form), cover the page with
  // a style, and so act as the user on the next click.
  // `tags` names the elements that may stay, each with the attributes it may keep. Any other
  // becomes its plain text, or with `unwrap` gives way to what is in it, but for `gone`, which
  // leave nothing. `visit` sees each one that stays with the attributes it was written with, and
  // turns it down by returning false. The result is a template: nothing in one loads or runs.
  function sanitize(html, { tags, unwrap = false, gone = [], comment, visit }) {
    const t = document.createElement('template');
    t.innerHTML = html;
    const comments = document.createTreeWalker(t.content, NodeFilter.SHOW_COMMENT);
    for (let c = comments.nextNode(), next; c; c = next) { next = comments.nextNode(); comment?.(c); c.remove(); }
    const refuse = node => {
      if (gone.includes(node.tagName.toUpperCase())) node.remove();
      else if (unwrap) node.replaceWith(...node.childNodes);
      else node.replaceWith(document.createTextNode(node.textContent));
    };
    for (const node of Array.from(t.content.querySelectorAll('*'))) {
      // Gone with an element above it.
      if (!t.content.contains(node)) continue;
      // The name is the writer's to choose, so only the list's own entries count for it.
      const tag = node.tagName, allowed = Object.hasOwn(tags, tag) ? tags[tag] : null;
      // Of these only what Markdown itself writes: a task's checkbox, a code block's Copy button.
      if (!allowed
          || (tag === 'INPUT' && node.getAttribute('type') !== 'checkbox')
          || (tag === 'BUTTON' && node.value !== own)) { refuse(node); continue; }
      const written = Object.fromEntries(node.getAttributeNames().map(name => [name, node.getAttribute(name)]));
      for (const [name, value] of Object.entries(written)) {
        const keep = allowed.includes(name)
          && (name !== 'class' || tag === 'BUTTON' || value.split(/\s+/).filter(Boolean).every(c => codeClass.test(c)));
        if (!keep) node.removeAttribute(name);
      }
      if (visit?.(node, written) === false) { refuse(node); continue; }
      if (tag === 'A' && node.hasAttribute('href') && !/^(?:https?:|mailto:)/i.test(written.href) && !('anchor' in node.dataset)) {
        const path = previewPath(written.href);
        if (!path) { node.replaceWith(...node.childNodes); continue; }
        // Keep a keyboard-accessible link, with no navigable local URL.
        node.setAttribute('href', '#');
        node.dataset.path = path;
        node.dataset.line = lineOf(written.href);
        if (!node.title) node.title = path;
      }
      if (tag === 'INPUT') node.setAttribute('disabled', '');
      // Words stay whole in a table, and only what no column could hold, such as a path, breaks.
      if ((tag === 'TD' || tag === 'TH') && /\S{33}/.test(node.textContent)) node.className = 'breaks';
    }
    return t;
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
    const dark = theme.dark !== false;
    document.documentElement.classList.toggle('light', !dark);
    document.getElementById('hl-dark').disabled = !dark;
    document.getElementById('hl-light').disabled = dark;
    root.setProperty('--muted', dark ? '#8d8d93' : '#6b6b70');
    root.setProperty('--faint', dark ? '#6f6f75' : '#8a8a90');
  }

  return { post, esc, el, fold, codeBlock, keepTabs, tokenizer, pictureURL, previewPath, lineOf, sanitize, setTheme };
})();
