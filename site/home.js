(() => {
  "use strict";

  const find = selector => document.querySelector(selector);
  const all = selector => document.querySelectorAll(selector);

  function select(key, value) {
    for (const button of all("[data-" + key + "]")) {
      button.setAttribute("aria-pressed", button.dataset[key] === value);
    }
  }

  const methods = find(".installer-methods");
  const command = find(".installer-line code");
  const copy = find(".installer-copy");
  const feedback = find(".installer [role=status]");
  let resetCopy;
  function clearCopy() {
    clearTimeout(resetCopy);
    copy.classList.remove("copied");
    copy.querySelector("span").textContent = "Copy";
    copy.querySelector("use").setAttribute("href", "#copy");
    feedback.textContent = "";
  }
  methods.hidden = copy.hidden = false;
  for (const method of methods.querySelectorAll("button")) {
    method.addEventListener("click", () => {
      clearCopy();
      select("command", method.dataset.command);
      command.textContent = method.dataset.command;
    });
  }
  copy.addEventListener("click", async () => {
    const text = command.textContent;
    try {
      await navigator.clipboard.writeText(text);
      if (command.textContent !== text) return;
      clearCopy();
      copy.classList.add("copied");
      copy.querySelector("span").textContent = "Copied";
      copy.querySelector("use").setAttribute("href", "#check");
      feedback.textContent = "Command copied.";
    } catch {
      if (command.textContent !== text) return;
      clearCopy();
      window.getSelection().selectAllChildren(command);
      copy.querySelector("span").textContent = "⌘C";
      feedback.textContent = "Command selected. Press Command C to copy.";
    }
    resetCopy = setTimeout(clearCopy, 2000);
  });

  // The page keeps working as a static download and feature guide without scripts.
  const nav = find("#navigation");
  const toggle = find(".nav-toggle");
  function showMenu(open) {
    nav.classList.toggle("open", open);
    toggle.setAttribute("aria-expanded", open);
    toggle.querySelector("use").setAttribute("href", open ? "#close" : "#menu");
    if (open) nav.querySelector("a").focus({ preventScroll: true });
  }
  toggle.hidden = false;
  toggle.addEventListener("click", () => showMenu(!nav.classList.contains("open")));
  document.addEventListener("click", event => {
    if (nav.classList.contains("open") && !toggle.contains(event.target)) showMenu(false);
  });
  document.addEventListener("focusin", event => {
    if (!nav.contains(event.target) && !toggle.contains(event.target)) showMenu(false);
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && nav.classList.contains("open")) {
      showMenu(false);
      toggle.focus();
    }
  });
  function expandLinkedDetail() {
    const target = document.getElementById(location.hash.slice(1));
    if (target?.matches("details")) target.open = true;
  }
  expandLinkedDetail();
  window.addEventListener("hashchange", expandLinkedDetail);
  find('a[href="#privacy"]').addEventListener("click", () => { find("#privacy").open = true; });

  // Direct file previews and Python's static server don't resolve Pages' clean URLs.
  if (location.protocol === "file:" || ["localhost", "127.0.0.1", "[::1]"].includes(location.hostname)) {
    for (const link of all("a[href]")) {
      const path = link.getAttribute("href");
      if (/^[a-z0-9-]+$/.test(path)) link.setAttribute("href", path + ".html");
    }
  }

  const shots = {
    home: ["Every session in one conversation. Answer a question, allow a command or write to a project without opening it, with your tasks and notes beside it.",
      "Home: what each session last said, a question with two choices, a command to allow, and a list of tasks and notes on the right."],
    chat: ["Read what an agent did and said without the noise of its terminal. Its steps, files and test results wait behind one line, and the terminal is one click away.",
      "A conversation with Claude Code about a usage chart, with three changed files and the diff of UsageChart.tsx beside it."],
    panes: ["Watch two agents work in the same project. One message box writes to the pane you picked, and a card shows up in the pane that needs you.",
      "Claude Code and Codex side by side. Codex waits for permission to run the billing tests."],
    review: ["Have Codex check what Claude Code changed, or the other way around. Problems show up at their line, and one click sends them back to be fixed.",
      "Codex found two problems in Claude Code’s changes. The first one stands under its line in the diff."],
    files: ["Open what an agent wrote without leaving the chat. Markdown reads as a page, code opens in a small editor, and ⌘S saves.",
      "The Files panel shows a release plan in Markdown as a page with a note and a checklist."],
    browser: ["The local server a session names opens beside the chat. Pick an element on the page to send it to the agent.",
      "The Browser panel shows the new usage chart on localhost beside the conversation that built it."]
  };
  const screen = find("#tour-screen");
  const imageButton = find(".tour-image");
  const dialog = find("#lightbox");
  for (const button of all("[data-shot]")) button.addEventListener("click", () => {
    const key = button.dataset.shot;
    select("shot", key);
    const [text, description] = shots[key];
    find(".tour-text").textContent = text;
    screen.alt = description;
    screen.srcset = "shots/" + key + ".webp 1240w, shots/" + key + "@2x.webp 2480w";
    screen.src = "shots/" + key + ".webp";
    imageButton.setAttribute("aria-label", "Enlarge the screenshot of " + button.textContent.trim());
  });
  imageButton.addEventListener("click", () => {
    const full = find("#full-screen");
    full.alt = screen.alt;
    full.src = screen.src.replace(/(?<!@2x)\.webp$/, "@2x.webp");
    dialog.showModal();
  });
  dialog.addEventListener("click", event => {
    if (event.target === dialog || event.target.closest("button")) dialog.close();
  });

  const host = find("#host-demo");
  const sleep = find("#sleep-demo");
  const simulation = {
    connected: ["asleep", "Asleep", "Running", "The Mac is asleep. Tests continue on build-01.", "Reconnect", "refresh"],
    asleep: ["resumed", "Connected", "Finished", "✓ 48 tests passed while the Mac was asleep.", "Replay example", "refresh"],
    resumed: ["connected", "Connected", "Running", "Running tests on build-01…", "Simulate sleep", "moon"]
  };
  sleep.addEventListener("click", () => {
    const [next, local, remote, output, action, icon] = simulation[host.dataset.host];
    host.dataset.host = next;
    host.querySelector(".local span").textContent = local;
    host.querySelector(".host span").textContent = remote;
    host.querySelector("[role=status]").textContent = output;
    sleep.querySelector("span").textContent = action;
    sleep.querySelector("use").setAttribute("href", "#" + icon);
  });
  document.documentElement.classList.add("ready");

  // The strands borrow the app icon's colors. Paint once, then only on resize.
  const canvas = find(".ribbon");
  const context = canvas.getContext("2d");
  if (!context) return;
  let lastWidth = 0;
  function drawRibbon() {
    const w = canvas.clientWidth;
    if (!w || lastWidth === w) return;
    lastWidth = w;
    const ratio = Math.min(devicePixelRatio || 1, 2, 3200 / w);
    canvas.width = w * ratio;
    canvas.height = canvas.clientHeight * ratio;
    context.scale(ratio, ratio);
    const narrow = w <= 760;
    const span = Math.min(1, w / 1140);
    let seed = 5;
    const random = () => (seed = seed * 16807 % 2147483647) / 2147483647;
    for (const side of [0, 1]) {
      context.save();
      if (side) {
        context.translate(w, 0);
        context.scale(-1, 1);
      }
      context.translate(0, 285);
      context.scale(1, narrow ? .46 : Math.max(.62, span));
      const ink = context.createLinearGradient(0, 0, w * .48, 0);
      ink.addColorStop(0, side ? "#8761ff" : "#29edbd");
      ink.addColorStop(.33, side ? "#bea3ff" : "#9bffea");
      ink.addColorStop(.63, side ? "#698aff" : "#57caff");
      ink.addColorStop(1, "#538dff00");
      context.strokeStyle = ink;
      context.fillStyle = ink;
      for (let i = 0; i < 108; i++) {
        const t = i / 107;
        const y = -226 + (side ? 47 : 0) + 306 * t;
        const twist = Math.sin(t * Math.PI);
        context.lineWidth = i % 16 === 0 ? 1.2 : .65;
        context.globalAlpha = (.1 + .33 * twist + random() * .13) * (.6 + span * .4);
        context.beginPath();
        context.moveTo(-4, y);
        context.bezierCurveTo(
          w * (.105 + .032 * twist), y + (side ? -158 : 130) * (t - .53),
          w * (.11 + .075 * t), 124 - 337 * t,
          w * .27, -24 + 24 * t
        );
        context.bezierCurveTo(w * .34, -98 + 169 * t, w * .43, 65 + t * 56, w * .5, 110);
        context.stroke();
      }
      for (let i = 0; i < 140; i++) {
        const x = random() * w * .3;
        const y = random() * 284 - 225 + 132 * x / w;
        context.globalAlpha = .065 + random() * .39;
        context.beginPath();
        context.arc(x, y, .38 + .95 * random(), 0, 2 * Math.PI);
        context.fill();
      }
      context.restore();
    }
  }
  new ResizeObserver(drawRibbon).observe(canvas);
})();
