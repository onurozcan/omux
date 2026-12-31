// A self-contained sample of omux. The fixtures below are the only markup it draws; what a
// visitor types is escaped. Everything stays in memory: no terminals, requests or storage.
(() => {
  "use strict";

  const demo = document.querySelector("#tour");
  const find = selector => demo.querySelector(selector);
  const frame = find(".window");
  const work = find(".workbench");
  const compact = matchMedia("(max-width: 959px)");
  const phone = matchMedia("(max-width: 759px)");
  const dialog = find("#quick-switch");
  const search = dialog.querySelector("input");

  const esc = text => String(text).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const icon = name => `<svg aria-hidden="true"><use href="#${name}"/></svg>`;
  const plural = (count, word) => `${count} ${word}${count === 1 ? "" : "s"}`;
  const clock = ago => new Date(Date.now() - ago * 60000).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });

  const agents = {
    claude: { name: "Claude Code", model: "Opus 5.6 · Auto", other: "codex", mark: `<span class="agent claude">${icon("provider-claude")}</span>` },
    codex: { name: "Codex", model: "gpt-5.5-codex · Auto", other: "claude", mark: `<span class="agent">${icon("provider-openai")}</span>` }
  };
  const projects = {
    orbit: { name: "orbit-web", initials: "OW", branch: "feat/usage", notes: "Check the weekly chart on a fresh account.\nConfirm February billing in a leap year.\nPut the CSV example into the release notes." },
    studio: { name: "studio", initials: "ST", branch: "launch/copy", notes: "Tone: warm and direct.\nKeep each spot under 15 seconds.\nFirst screening on Friday." },
    field: { name: "fieldnotes", initials: "FI", branch: "main", notes: "Test sync in airplane mode.\nAsk hikers which map layers they miss." }
  };
  const release = `<h3>Release 2.4</h3>
    <p>The weekly report opens the dashboard. Everything else on this page ships with it.</p>
    <blockquote><strong>Note</strong>The daily chart stays at <code>/dashboard?range=today</code> until the next release.</blockquote>
    <h4>Checklist</h4>`;
  const checks = ["Weekly chart, compared with the week before", "Days without requests count as zero", "February invoices in a leap year", "CSV export in the API guide"];
  const chartPatch = `@@ -1,12 +1,15 @@
-import { Card, LineChart } from "../ui"
+import { Card, Delta, LineChart } from "../ui"
+import { fillDays } from "./days"
 import { useRequests } from "./requests"

-export function UsageChart() {
-  const requests = useRequests("today")
+export function UsageChart({ days = 7 }) {
+  const requests = useRequests(days * 2)
+  const [previous, current] = fillDays(requests, days)

   return (
-    <Card title="Requests today">
-      <LineChart data={requests} />
+    <Card title={\`Requests in \${days} days\`}>
+      <Delta current={current} previous={previous} />
+      <LineChart data={current} label="Requests per day" />
     </Card>
   )
 }`;
  const billingPatch = `@@ -1,5 +1,9 @@
 import { nextInvoice } from "./schedule"

-test("adds 30 days", () => {
-  expect(nextInvoice("2026-01-01")).toBe("2026-01-31")
+test("January 31 rolls to the end of February", () => {
+  expect(nextInvoice("2026-01-31")).toBe("2026-02-28")
+})
+
+test("a leap year has one day more", () => {
+  expect(nextInvoice("2028-01-31")).toBe("2028-02-29")
 })`;

  // Status: needs (waits for the visitor), working, done, idle (not running) or shell.
  const sample = () => ({
    chart: {
      name: "Usage chart", project: "orbit", agent: "claude", status: "done", ago: 3, context: "21.0k of 1M", used: 3,
      draft: "Now add a 30-day view, with a switch between the two.",
      turns: [{
        you: "Add a weekly usage chart to the dashboard.", at: clock(3), before: "I’ll look at how the dashboard loads its requests first.",
        steps: ["Read dashboard.tsx", "Read UsageChart.tsx", "Wrote days.ts", "Wrote UsageChart.tsx", "Edited dashboard.tsx", "Ran pnpm test usage"], worked: "24s",
        says: `<p>The dashboard now opens with the <strong>last seven days</strong>, compared with the week before.</p>
          <ul><li><code>UsageChart.tsx</code> draws the week and the change since the last one.</li>
          <li><code>days.ts</code> counts days without requests as zero. The old chart skipped them.</li></ul>
          <p>It runs at <button class="link" data-panel="browser">localhost:5174</button>. Should I add a 30-day view next to it?</p>`,
        files: "3 files +16 −7", tests: "✓ 3 tests passed"
      }],
      changes: [
        ["UsageChart.tsx", "src/dashboard", "M", 8, 5, chartPatch],
        ["days.ts", "src/dashboard", "U", 6, 0, `New file
+// Days without a request count as zero, so a quiet week keeps its shape.
+export function fillDays(requests: Request[], days: number) {
+  const perDay = new Map(requests.map(r => [r.day, r.count]))
+  const series = lastDays(days * 2).map(day => perDay.get(day) ?? 0)
+  return [series.slice(0, days), series.slice(days)]
+}`],
        ["dashboard.tsx", "src/dashboard", "M", 2, 2, `@@ -4,8 +4,8 @@
 export function Dashboard() {
   return (
     <main>
-      <Summary range="today" />
-      <UsageChart />
+      <Summary range="week" />
+      <UsageChart days={7} />
     </main>
   )
 }`]
      ],
      helpers: [["Find where requests are loaded", "Explore · 9 steps · 14s"]],
      review: {
        summary: "The week is counted correctly and the empty days are covered. One case shows a wrong change.",
        findings: [
          ["UsageChart.tsx", 11, "A new account shows a drop of 100%", "With nothing in the week before, Delta divides by zero. Leave it out until there are two weeks to compare."],
          ["days.ts", 4, "Days follow the server’s time zone", "A request at 23:30 in Berlin counts for the next day. Pass the account’s time zone to lastDays."]
        ],
        fixed: `<p>Both are fixed. A new account shows its first week without a change, and the days follow the account’s time zone.</p>`,
        after: "2 files +6 −2", tests: "✓ 5 tests passed"
      }
    },
    test: {
      name: "Billing tests", project: "orbit", agent: "codex", status: "needs", ago: 1, context: "38.8k of 258k", used: 15, draft: "",
      asks: { why: "The tests start a local database, which needs the network.", command: "pnpm test billing" },
      turns: [{
        you: "Check invoicing at the end of February.", at: clock(1), before: "I’ll read the billing schedule and its tests.",
        steps: ["Read schedule.ts", "Edited billing.test.ts", "Asked to run pnpm test billing"], says: ""
      }],
      changes: [["billing.test.ts", "src/billing", "M", 6, 2, billingPatch]], helpers: []
    },
    server: {
      name: "Dev server", project: "orbit", status: "shell", line: "pnpm dev · localhost:5174", ago: 40,
      output: "<b>~/orbit-web</b> feat/usage\n$ pnpm dev\n\n  VITE v6.2.0  ready in 214 ms\n\n  ➜  Local:   http://localhost:5174/\n  ➜  press h + enter to show help\n"
    },
    docs: {
      name: "API docs", project: "orbit", agent: "claude", status: "idle", ago: 52, context: "18.2k of 1M", used: 2, draft: "",
      turns: [{
        you: "Document how to export a report.", at: clock(52), before: "", steps: ["Read route.ts", "Wrote reports.md", "Checked the links"], worked: "18s",
        says: "<p>The guide has a page for exports now: one CSV request with its dates, and a table of the fields. Should it also say how large a file can get?</p>"
      }], changes: [], helpers: []
    },
    launch: {
      name: "Launch copy", project: "studio", agent: "codex", status: "done", fresh: true, ago: 12, context: "24.1k of 258k", used: 9, draft: "",
      turns: [{
        you: "Write the opening lines for our coffee subscription launch.", at: clock(14), before: "", steps: ["Read the brief", "Edited headlines.md", "Wrote email.md"], worked: "1m 12s",
        says: "<p>Two directions are in <code>campaign/headlines.md</code>. I’d go with “Your next favorite roast”: it leads with the tasting and doesn’t need a discount.</p>",
        files: "2 files +6 −1"
      }],
      changes: [
        ["headlines.md", "campaign", "M", 2, 1, "@@ -1,2 +1,3 @@\n # Headlines\n-Coffee for everyone\n+Your next favorite roast\n+Taste a different origin each Friday"],
        ["email.md", "campaign", "U", 4, 0, "New file\n+# Friday’s first cup is on us\n+\n+Meet your neighborhood roaster.\n+Reserve a tasting."]
      ], helpers: []
    },
    trailer: {
      name: "Episode 01", project: "studio", agent: "claude", status: "working", doing: "Reading shot-list.md, step 2 of 3", ago: 2, context: "33.7k of 1M", used: 4, draft: "",
      turns: [{
        you: "Give the pilot a sharper opening and end on a cliffhanger.", at: clock(2), before: "I’ll open on the empty station and move the voicemail ahead of the train.",
        steps: ["Read the series bible", "Edited episode-01.md", "Reading shot-list.md"], says: ""
      }],
      changes: [["episode-01.md", "series", "M", 3, 1, "@@ -3,3 +3,5 @@\n ## Opening\n-A train arrives.\n+The station clock stops at midnight.\n+Her phone rings.\n+Tomorrow’s date lights up the screen.\n ## Titles"]], helpers: []
    },
    maps: {
      name: "Offline maps", project: "field", agent: "claude", status: "needs", ago: 1, context: "19.4k of 1M", used: 2, draft: "",
      asks: {
        question: "Where should downloaded maps be kept?",
        choices: [["In the app’s cache", "iOS may clear it when space runs low. Nothing to manage for people."], ["In the app’s documents", "Stays until someone deletes it. Needs a screen that lists the maps."]]
      },
      turns: [{
        you: "Save maps for offline hikes.", at: clock(1), before: "There are two sensible places for the downloads, and they differ in what happens when the phone runs out of space.", steps: ["Read Sync.swift"], says: ""
      }], changes: [], helpers: []
    }
  });
  const initial = () => ({
    view: "session", id: "chart", project: "orbit", panel: "browser", sidebar: !compact.matches, focus: false, terminal: false, split: false, target: 0,
    filter: "all", kind: "message", to: "orbit", homeDraft: "", card: null, open: new Set(), file: {}, doc: null, month: false, days30: false,
    ticks: [true, true, false, false], made: 0, sessions: sample(), notes: {}, homeNotes: "Release on Thursday, after the billing fix.\n\nCoffee launch: first tasting is Friday at 5.\n\nPeople ask for the CSV export most. Put it first in the release notes.",
    tasks: [
      { text: "Rate limits for the export endpoint", project: "orbit" }, { text: "Portrait cut of the trailer", project: "studio" },
      { text: "Dark icons for the map", project: "field" }, { text: "Update the pricing page", project: "orbit", done: true }
    ]
  });
  let state = initial();
  let timers = [];
  const session = () => state.sessions[state.id];
  const inProject = key => Object.keys(state.sessions).filter(id => state.sessions[id].project === key);
  const pair = () => ["chart", "test"];
  const target = () => state.split ? pair()[state.target] : state.id;
  const visible = id => state.view === "session" && (state.split ? pair().includes(id) : state.id === id);
  const later = (delay, run) => { timers.push(setTimeout(() => { run(); render(); }, delay)); };
  const announce = message => { find("#demo-status").textContent = message; };
  const pressed = on => `aria-pressed="${!!on}"`;
  const labels = { needs: "Needs you", working: "Working", done: "Done", idle: "Not running", shell: "Shell", stopped: "Stopped" };
  const badge = key => `<span class="initials ${key}">${projects[key].initials}</span>`;
  const sum = list => list.reduce((all, file) => [all[0] + file[3], all[1] + file[4]], [0, 0]);
  const count = ([added, removed]) => `<b>+${added}</b>${removed ? ` <em>−${removed}</em>` : ""}`;
  const tinted = text => esc(text).replace(/\+\d+/, "<b>$&</b>").replace(/−\d+/, "<em>$&</em>");

  // MARK: Pieces of a session

  function line(s) {
    if (s.status === "needs") return `<small class="needs">${s.asks.command ? `Wants your OK for <code>${s.asks.command}</code>` : s.asks.question}</small>`;
    if (s.status === "working") return `<small class="working">${esc(s.doing)}</small>`;
    if (s.status === "shell") return `<small>${s.line}</small>`;
    if (s.status === "stopped") return "<small>Stopped before the tests ran</small>";
    const files = s.turns?.at(-1)?.files;
    return s.status === "done" ? `<small class="done">Done${files ? " · " + tinted(files) : ""}</small>` : "";
  }
  const mark = s => `<span class="mark ${s.status}">${{ needs: "!", done: icon("check"), shell: icon("terminal") }[s.status] || ""}</span>`;
  const row = id => {
    const s = state.sessions[id];
    return `<button class="session" data-open="${id}" ${pressed(state.view === "session" && target() === id)}>${mark(s)}
      <span><span class="name">${esc(s.name)}</span>${line(s)}<span class="sr">${labels[s.status]}</span></span><time>${s.ago < 2 ? "now" : s.ago + "m"}</time></button>`;
  };

  function request(id) {
    const { asks, agent } = state.sessions[id];
    if (!asks) return "";
    if (asks.command) return `<div class="request" role="group" aria-label="${agents[agent].name} asks to run a command">
      <p><i class="led waiting"></i>${asks.why}</p><code>${asks.command}</code>
      <div class="choices"><button data-answer="deny" data-for="${id}">Cancel turn</button><button class="second" data-answer="always" data-for="${id}">Always allow <span>commands starting with ${asks.command}</span></button>
      <button class="go" data-answer="allow" data-for="${id}">Allow once</button></div></div>`;
    return `<div class="request" role="group" aria-label="${agents[agent].name} has a question"><strong>${asks.question}</strong>
      ${asks.choices.map(([name, detail], i) => `<button class="choice" data-choice="${i}" data-for="${id}"><i></i><span>${name} <small>${detail}</small></span></button>`).join("")}</div>`;
  }

  function turn(id, t, i) {
    const s = state.sessions[id], a = agents[s.agent], key = id + i, last = i === s.turns.length - 1;
    const live = last && s.status === "working", waits = last && s.status === "needs";
    // The question a session waits for is on screen already.
    const hidden = t.steps.length && !(waits && s.asks.question);
    const label = t.worked ? "worked for " + t.worked : plural(t.steps.length, "step");
    const foot = [t.files && `<button data-panel="changes">${icon("file")}${tinted(t.files)}</button>`, t.tests && `<span class="${t.tests[0] === "✓" ? "good" : "bad"}">${t.tests}</span>`,
      last && !live && s.changes.length && s.status === "done" && !state.split && `<button data-action="commit">Commit…</button>`].filter(Boolean);
    return `<article class="turn" data-turn="${i}">
      <div class="you">${state.split ? "" : `<button class="back" data-back="${i}" title="Go back to before this message" aria-label="Go back to before this message">${icon("undo")}</button>`}<p>${esc(t.you).replace(/\n/g, "<br>")}</p></div>
      <div class="lead">${a.mark}<strong>${a.name}</strong>${hidden && !live ? `<button data-steps="${key}" aria-expanded="${state.open.has(key)}">${label}${icon("chevron")}</button>` : ""}</div>
      ${t.before ? `<p>${t.before}</p>` : ""}
      ${state.open.has(key) ? `<ol class="steps">${t.steps.map(step => `<li>${step}</li>`).join("")}</ol>` : ""}
      ${t.says}
      ${live ? `<div class="status"><i class="led"></i>Working<span>${esc(s.doing.split(",")[0])}</span>${t.steps.length ? `<button data-steps="${key}" aria-expanded="${state.open.has(key)}">${plural(t.steps.length, "step")}${icon("chevron")}</button>` : ""}</div>` : ""}
      ${waits && s.asks.question ? '<div class="status waits"><i class="led waiting"></i>Waiting for your answer</div>' : ""}
      ${foot.length ? `<div class="chips">${foot.join("")}</div>` : ""}</article>`;
  }

  function tui(id) {
    const s = state.sessions[id];
    if (!s.agent) return s.output + "\n<i class=\"caret\"></i>";
    const plain = html => html.replace(/<li>/g, "\n  • ").replace(/<[^>]+>/g, "").replace(/\s*\n\s*(?!•)/g, "\n  ").trim();
    return `<b>${agents[s.agent].name}</b>\n  ${agents[s.agent].model} · ~/${projects[s.project].name}\n` + s.turns.map(t =>
      `\n&gt; ${esc(t.you)}\n${t.before ? `\n● ${t.before}\n` : ""}${t.steps.map(step => `\n● ${step}`).join("")}\n${t.says ? `\n● ${plain(t.says)}\n` : ""}`).join("") +
      (s.asks ? `\n<u>${s.asks.command ? `Allow ${s.asks.command}?` : s.asks.question}</u>\n` : "") + '\n&gt; <i class="caret"></i>';
  }

  // MARK: The card above the message box

  function card() {
    const s = session(), c = state.card;
    if (s.asks) return request(state.id);
    if (!c || c.id !== state.id) return "";
    const total = sum(s.changes);
    if (c.kind === "commit") return `<div class="request" role="group" aria-label="Commit"><input class="title" aria-label="Commit message" autocomplete="off" value="${esc(c.title)}">
      <div class="names">${s.changes.map(file => `<code>${file[0]}</code>`).join("")}<span>${count(total)}</span></div>
      <div class="choices"><span>on ${projects[s.project].branch}</span><button data-action="dismiss">Cancel</button><button class="second" data-action="commit-pr">Commit and open PR</button><button class="go" data-action="commit-now">Commit ${plural(s.changes.length, "file")}</button></div></div>`;
    if (c.kind === "committed") return `<div class="request bar" role="group" aria-label="Commit"><span class="mark done">${icon("check")}</span><strong>${c.pushed ? c.pushed : "Committed"}</strong>
      <span>${plural(c.files.length, "file")} on ${projects[s.project].branch}</span><div class="choices">${c.pushed ? "" : `<button data-action="uncommit">Undo</button><button class="second" data-action="push">Push</button>`}<button data-action="dismiss" aria-label="Close">${icon("close")}</button></div></div>`;
    if (c.kind === "back") return `<div class="request" role="group" aria-label="Go back"><strong>Go back to before ${s.turns[c.turn].at}?</strong>
      ${s.changes.length ? `<div class="names">${s.changes.map(file => `<code>${file[0]}</code>`).join("")}<span>${count(total)}</span></div>` : "<p>No file was changed since.</p>"}
      <p>What a command did stays.</p>
      <div class="choices"><button data-action="dismiss">Cancel</button><button class="go" data-action="back-now">Go back</button></div></div>`;
    if (c.kind === "went") return `<div class="request bar" role="group" aria-label="Go back"><span class="mark done">${icon("check")}</span><strong>Back to before ${c.at}</strong><span>${plural(c.changes.length, "file")} restored</span>
      <div class="choices"><button class="second" data-action="back-undo">Undo</button><button data-action="dismiss" aria-label="Close">${icon("close")}</button></div></div>`;
    return "";
  }

  // MARK: The panel on the right

  const tabs = { files: ["Files", "project"], changes: ["Changes", "changes"], browser: ["Browser", "browser"], agents: ["Agents", "people"], notes: ["Notes", "note"], messages: ["Messages", "messages"] };

  function diff(id, file, bare) {
    const s = state.sessions[id], found = s.reviewed === "found" ? s.review.findings : [];
    let before = 0, after = 0;
    return file[5].split("\n").map(text => {
      const at = /^@@ -(\d+),\d+ \+(\d+)/.exec(text);
      if (at || text === "New file") { [before, after] = at ? [at[1] - 1, at[2] - 1] : [0, 0]; return bare ? "" : `<span class="hunk">${esc(text)}</span>`; }
      const kind = text[0] === "+" ? "add" : text[0] === "-" ? "gone" : "";
      if (kind !== "add") before++;
      if (kind !== "gone") after++;
      const note = kind !== "gone" && found.find(f => f[0] === file[0] && f[1] === after);
      return `<span class="${kind}"><i>${kind === "gone" ? before : after}</i>${kind === "add" ? "+" : kind === "gone" ? "−" : " "}<code>${esc(text.slice(1)) || " "}</code></span>` +
        (note ? `<div class="finding"><strong>${agents[agents[s.agent].other].mark}${note[2]}</strong><p>${note[3]}</p></div>` : "");
    }).join("");
  }

  function changes() {
    const s = session();
    if (!s.changes?.length) return `<div class="empty">${icon("changes")}<strong>No changes</strong><p>Nothing differs from HEAD.</p></div>`;
    const at = Math.min(state.file[state.id] || 0, s.changes.length - 1), other = agents[agents[s.agent].other];
    const bars = file => { const all = file[3] + file[4], up = Math.max(1, Math.round(file[3] / all * 5)); return `<i class="bars">${"<u></u>".repeat(up)}${"<s></s>".repeat(5 - up)}</i>`; };
    const review = s.reviewed === "reading" ? `<div class="review"><strong>${other.mark}${other.name} reads the changes…</strong></div>`
      : s.reviewed === "found" ? `<div class="review"><strong>${other.mark}${other.name} found ${plural(s.review.findings.length, "problem")}</strong><p>${s.review.summary}</p>
        ${s.review.findings.map(f => `<button data-finding="${f[0]}"><i class="led waiting"></i><span>${f[2]}<small>${f[0]}:${f[1]}</small></span></button>`).join("")}
        <button class="go" data-action="send-findings">Send ${s.review.findings.length} to ${agents[s.agent].name}</button></div>`
      : s.reviewed === "clean" ? `<div class="review"><strong>${other.mark}${other.name} found nothing to fix</strong></div>` : "";
    return `<div class="panel-head">${plural(s.changes.length, "changed file")} <small>vs HEAD</small></div>
      <div class="files">${s.changes.map((file, i) => `<button data-file="${i}" ${pressed(i === at)}><i class="${file[2]}">${file[2]}</i><span>${file[0]} <small>${file[1]}</small></span>${count([file[3], file[4]])}${bars(file)}</button>`).join("")}</div>
      <pre class="diff" tabindex="0" aria-label="Diff of ${s.changes[at][0]}">${diff(state.id, s.changes[at])}</pre>${review}
      <div class="panel-foot">${s.agent && s.status !== "working" && s.status !== "needs" ? `<button data-action="review" ${s.reviewed === "reading" ? "disabled" : ""}>Review ${s.reviewed ? "again" : "with " + other.name}</button><button data-action="commit">Commit…</button>` : ""}</div>`;
  }

  function files() {
    const s = session(), extra = (s.changes || []).map(file => [file[1] + "/" + file[0], file]);
    const known = { orbit: ["docs/release.md", "package.json", "README.md"], studio: ["README.md"], field: ["Sources/Sync.swift", "README.md"] }[s.project];
    const list = [...known, ...extra.map(([path]) => path)].sort((a, b) => b.includes("/") - a.includes("/") || a.localeCompare(b));
    const open = list.includes(state.doc) ? state.doc : list[0], changed = extra.find(([path]) => path === open)?.[1];
    const other = { "package.json": '{\n  "name": "orbit-web",\n  "scripts": {\n    "dev": "vite",\n    "test": "vitest run"\n  }\n}', "README.md": `# ${projects[s.project].name}`, "Sources/Sync.swift": "/// Uploads new photos every 30 seconds.\nfinal class Sync {\n  let interval: TimeInterval = 30\n}" };
    const body = open === "docs/release.md" ? `<div class="page">${release}${checks.map((text, i) => `<label><input type="checkbox" data-tick="${i}" ${state.ticks[i] ? "checked" : ""}>${text}</label>`).join("")}</div>`
      : `<pre class="diff" tabindex="0" aria-label="${open}">${(changed ? changed[5].split("\n").filter(text => !/^(-|@@|New file)/.test(text)).map(text => text.slice(1)) : other[open].split("\n")).map((text, i) => `<span><i>${i + 1}</i><code>${esc(text) || " "}</code></span>`).join("")}</pre>`;
    return `<div class="panel-head">${projects[s.project].name}</div><div class="files tree">${list.map(path => `<button data-doc="${path}" ${pressed(path === open)}>${icon("file")}<span>${path.split("/").pop()} <small>${path.split("/").slice(0, -1).join("/")}</small></span></button>`).join("")}</div>
      <div class="panel-head file-name">${open.split("/").pop()}</div>${body}`;
  }

  function website() {
    const pages = {
      test: ["billing", "Next invoice", "$29.00", "February 28 · Starter plan"], docs: ["docs/reports", "Developer guide", "Export a report", "GET /reports?format=csv"],
      launch: ["tasting", "Friday tastings", "Your next favorite roast", "Meet your neighborhood roaster."], trailer: ["episode/01", "Episode 01", "The last train", "The station clock stops at midnight."],
      maps: ["map", "Offline maps", "Kungsleden, day 3", "12 km · 340 m up"]
    };
    const other = pages[state.id], month = state.month && state.days30;
    const curve = month ? "M0 118 18 99 28 110 45 89 56 92 71 56 85 67 92 51 103 76 121 64 130 81 149 53 165 42 180 60 196 51 217 43 230 54 244 25 263 42 279 17 293 29 310 14 320 18"
      : "M0 116C18 104 32 82 53 84S88 42 107 52 136 84 160 72 192 40 213 50 246 32 267 34 300 10 320 14";
    return `<div class="address">${icon("home")}localhost:5174/${other ? other[0] : ""}</div><div class="web ${session().project}">
      <div class="site"><i></i>${{ orbit: "Orbit", studio: "Studio", field: "Fieldnotes" }[session().project]}
        ${!other && state.days30 ? `<div><button data-range="7" ${pressed(!month)}>7 days</button><button data-range="30" ${pressed(month)}>30 days</button></div>` : ""}</div>
      ${other ? `<p class="label">${other[1]}</p><strong>${other[2]}</strong><p>${other[3]}</p>` : `<p class="label">Requests in ${month ? 30 : 7} days</p>
        <strong>${month ? "108,241" : "24,806"} <span>↗ ${month ? "24.8%" : "18.2%"}</span></strong>
        <svg viewBox="0 0 320 144" preserveAspectRatio="none" class="plot" role="img" aria-label="Requests rising over ${month ? 30 : 7} days">
          <defs><linearGradient id="area" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#6cfad0" stop-opacity=".36"/><stop offset="1" stop-color="#6cfad0" stop-opacity="0"/></linearGradient></defs>
          <path d="M0 20H320M0 65H320M0 110H320" stroke="#ffffff20" stroke-dasharray="3 5"/><path d="${curve}V144H0Z" fill="url(#area)"/><path d="${curve}" stroke="#7dedd1" stroke-width="2" vector-effect="non-scaling-stroke"/></svg>
        <div class="axis">${(month ? ["1", "7", "14", "21", "30"] : ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]).map(day => `<span>${day}</span>`).join("")}</div>
        <div class="endpoints"><b>Top endpoints</b>${["/api/events", "/api/reports", "/api/billing"].map((name, i) => `<div><code>${name}</code><span>${(month ? ["62,110", "29,204", "16,927"] : ["14,216", "7,128", "3,462"])[i]}</span></div>`).join("")}</div>`}</div>`;
  }

  function panel() {
    const s = session();
    if (state.panel === "changes") return changes();
    if (state.panel === "files") return files();
    if (state.panel === "browser") return website();
    if (state.panel === "agents") return s.helpers?.length ? `<div class="panel-head">${plural(s.helpers.length, "agent")}</div><div class="files">${s.helpers.map(([name, detail]) => `<div class="helper"><span class="mark done">${icon("check")}</span><span>${name}<small>${detail}</small></span></div>`).join("")}</div>`
      : `<div class="empty">${icon("people")}<strong>No agents</strong><p>Agents this session starts show up here.</p></div>`;
    if (state.panel === "messages") return s.turns ? `<div class="panel-head">${plural(s.turns.length, "message")}</div><div class="files">${s.turns.map((t, i) => `<button class="message" data-jump="${i}"><span>${esc(t.you)}<small>${t.at}</small></span></button>`).join("")}</div>`
      : `<div class="empty">${icon("messages")}<strong>No messages</strong><p>This session is a shell.</p></div>`;
    return `<div class="panel-head">Notes <small>${projects[s.project].name}</small></div><textarea class="notes" data-notes="${s.project}" aria-label="Project notes" spellcheck="false">${esc(state.notes[s.project] ?? projects[s.project].notes)}</textarea>`;
  }

  // MARK: Home

  const kinds = { all: () => true, needs: s => s.status === "needs", working: s => s.status === "working", fresh: s => s.fresh };
  function entries() {
    const list = Object.keys(state.sessions).filter(id => state.sessions[id].agent && state.sessions[id].turns.length && kinds[state.filter](state.sessions[id]))
      .sort((a, b) => state.sessions[b].ago - state.sessions[a].ago);
    return list.map(id => {
      const s = state.sessions[id], t = s.turns.at(-1);
      const text = s.asks ? t.before : s.status === "working" ? esc(s.doing) : t.says.replace(/<\/(p|li)>/g, " ").replace(/<(?!\/?(code|strong)\b)[^>]+>/g, "") || t.before;
      return `<article class="entry ${s.status}"><button class="tile" data-open="${id}" aria-label="Open ${esc(s.name)}">${badge(s.project)}<i class="led ${s.status}"></i></button><div>
        <header><button data-open="${id}">${esc(s.name)}</button><span>${projects[s.project].name}</span><time>${clock(s.ago)}</time></header><p>${text}</p>${request(id)}
        ${s.fresh ? `<div class="after"><button data-reply="${id}">Reply</button><button data-settle="${id}">Looks good</button></div>` : ""}</div></article>`;
    }).join("") || `<div class="empty">${icon("check")}<strong>${{ needs: "Nothing waits for you.", working: "Nobody is at work.", fresh: "Nothing new." }[state.filter]}</strong></div>`;
  }
  function side() {
    return `<div class="tasks">${state.tasks.map((task, i) => `<div class="task ${task.done ? "done" : ""}"><label><input type="checkbox" data-task="${i}" ${task.done ? "checked" : ""}><span>${esc(task.text)}</span></label>
        <span class="${task.project}">${projects[task.project].name}</span>${task.done ? "" : task.id ? `<button data-open="${task.id}">Open</button>` : `<button data-start="${i}">Start</button>`}</div>`).join("")}
      ${state.tasks.some(task => task.done) ? '<button class="clear" data-action="clear">Clear done</button>' : ""}</div>
      <h3>Notes</h3><textarea class="notes" data-notes="home" aria-label="Your notes" spellcheck="false">${esc(state.homeNotes)}</textarea>`;
  }

  // MARK: Drawing

  // A region is only touched when what it shows changed: focus and scrolling stay where they are.
  function put(region, html) {
    if (!region || region.drawn === html) return;
    region.drawn = html;
    region.innerHTML = html;
  }
  const box = extra => `<form class="box"><div class="aim"></div><textarea rows="1" aria-label="Message" autocomplete="off"></textarea>
    <div class="tools">${extra}<button class="send" aria-label="Send" title="Send">${icon("arrow")}</button></div></form>`;
  const layouts = {
    home: () => `<section class="chat feed" aria-label="Home"><div class="thread" tabindex="0" role="region" aria-label="All sessions"></div>${box('<span class="to"></span>')}</section><section class="panel side" aria-label="Tasks and notes"></section>`,
    session: () => `<section class="chat" aria-label="Sample conversation"><div class="thread" tabindex="0" role="region" aria-label="Conversation"></div><div class="slot"></div>${box('<span class="how"></span>')}</section><section class="panel" aria-label="Session panel"></section>`,
    split: () => `<section class="pane" data-pane="0"></section><section class="pane" data-pane="1"></section><div class="chat shared">${box('<span class="how"></span>')}</div>`
  };

  function render(message = "") {
    syncApproval();
    const active = document.activeElement, data = active?.closest?.("#tour button") ? Object.entries(active.dataset)[0] : null;
    const home = state.view === "home", s = session(), wide = !phone.matches;
    const kind = home ? "home" : state.split ? "split" : "session";
    const shown = home ? wide : kind === "session" && state.panel && !state.focus;
    frame.dataset.view = kind;
    frame.classList.toggle("collapsed", home || state.focus || !state.sidebar);
    frame.classList.toggle("no-panel", !shown);
    const drawer = state.sidebar && compact.matches;
    frame.classList.toggle("drawer", drawer);
    find(".demo-work").inert = drawer;
    find(".drawer-shade").hidden = !drawer;
    find('[data-action="sidebar"]').setAttribute("aria-expanded", !home && state.sidebar && !state.focus);

    const all = Object.values(state.sessions), needs = all.filter(kinds.needs).length;
    put(find(".rail"), `<button data-action="home" ${pressed(home)} title="Home" aria-label="Home${needs ? `, ${needs} need you` : ""}">${icon("home")}${needs ? `<b>${needs}</b>` : ""}</button>
      ${Object.keys(projects).map(key => { const mine = inProject(key).map(id => state.sessions[id].status), dot = ["needs", "working", "done"].find(status => mine.includes(status));
        return `<button data-project="${key}" ${pressed(!home && s.project === key)} title="${projects[key].name}" aria-label="${projects[key].name}">${badge(key)}${dot ? `<i class="led ${dot}"></i>` : ""}</button>`; }).join("")}`);
    const mine = inProject(s.project), running = mine.filter(id => state.sessions[id].status !== "idle"), past = mine.filter(id => state.sessions[id].status === "idle");
    put(find("#demo-sidebar"), `<button class="project-name" data-action="search">${projects[s.project].name}${icon("chevron")}</button><h3>Sessions</h3>${running.map(row).join("")}
      ${past.length ? `<h4>Not running</h4>${past.map(row).join("")}` : ""}<div class="profile"><span>JD</span>Jamie<button data-action="reset" title="Reset demo" aria-label="Reset demo">${icon("refresh")}</button></div>`);
    put(find(".bar-main"), home ? `<strong>Home</strong><div class="filters" role="group" aria-label="Show">${[["all", "All"], ["needs", "Needs you"], ["working", "Working"], ["fresh", "New"]].map(([key, name]) => {
        const some = key === "all" ? 0 : all.filter(kinds[key]).length; return `<button data-filter="${key}" class="${key}" ${pressed(state.filter === key)}>${name}${some ? ` <b>${some}</b>` : ""}</button>`; }).join("")}</div><span class="gap"></span><button data-action="search" title="Quick switch (⌘K)">${icon("search")}<span>⌘K</span></button>`
      : state.split ? `<span class="folder">${icon("project")}${projects.orbit.name}</span><small>2 panes</small><span class="gap"></span><button data-action="split">${icon("close")}<span>Close split</span></button>`
      : `<i class="led ${s.status}"></i><strong>${esc(s.name)}</strong><span class="gap"></span>${s.context ? `<span class="meter"><i><u style="width:${s.used}%"></u></i>${s.context}</span>` : ""}
        ${s.agent ? `<button data-action="terminal" ${pressed(state.terminal)}>${icon("terminal")}<span>${state.terminal ? "Chat" : "Terminal"}</span></button>` : ""}
        <button data-action="focus" ${pressed(state.focus)}>${icon("focus")}<span>Focus</span></button><button data-action="panel" ${pressed(shown)} aria-label="Panel" title="Show or hide the panel">${icon("panel")}</button>`);
    put(find(".bar-panel"), home ? "Tasks" : kind === "split" ? "" : `<button data-panel="chat" ${pressed(!state.panel)}>${icon("messages")}<span>Chat</span></button>` + Object.entries(tabs).map(([key, [name, symbol]]) => {
      const some = key === "changes" ? s.changes?.length : 0;
      return `<button data-panel="${key}" ${pressed(state.panel === key && !state.focus)} title="${name}" aria-label="${name}">${icon(symbol)}${some ? `<b>${some}</b>` : ""}<span>${name}</span></button>`; }).join(""));
    if (work.dataset.kind !== kind) { work.dataset.kind = kind; work.innerHTML = layouts[kind](); }

    if (home) {
      const thread = find(".thread"), first = !thread.drawn;
      put(thread, entries());
      // The newest is at the end, next to the message box.
      if (first) thread.scrollTop = thread.scrollHeight;
      put(find(".panel"), side());
      put(find(".to"), `${[["message", "Message"], ["task", "Task"], ["note", "Note"]].map(([key, name]) => `<button type="button" data-kind="${key}" ${pressed(state.kind === key)}>${name}</button>`).join("")}
        ${state.kind === "note" ? "" : `<i></i>${Object.keys(projects).map(key => `<button type="button" class="${key}" data-to="${key}" ${pressed(state.to === key)}>@${projects[key].name}</button>`).join("")}`}`);
    } else if (kind === "split") {
      pair().forEach((id, i) => { const one = state.sessions[id], pane = find(`[data-pane="${i}"]`), at = pane.querySelector(".thread")?.scrollTop;
        const html = `<header><b>${i + 1}</b><i class="led ${one.status}"></i><strong>${one.name}</strong><small>${labels[one.status]}</small></header><div class="thread" tabindex="0" role="region" aria-label="${one.name}">${one.turns.map((t, n) => turn(id, t, n)).join("")}</div>${request(id)}`;
        pane.classList.toggle("target", state.target === i);
        if (pane.drawn !== html) { put(pane, html); const body = pane.querySelector(".thread"); body.scrollTop = at ?? body.scrollHeight; } });
    } else {
      const thread = find(".thread"), end = thread.scrollHeight - thread.scrollTop - thread.clientHeight < 40, key = state.id + state.terminal;
      const shell = state.terminal || !s.agent;
      thread.classList.toggle("screen", shell);
      put(thread, shell ? `<pre>${tui(state.id)}</pre>` : s.turns.map((t, i) => turn(state.id, t, i)).join(""));
      if (thread.dataset.key !== key) { thread.dataset.key = key; thread.scrollTop = 0; } else if (end) thread.scrollTop = thread.scrollHeight;
      put(find(".slot"), shell && !s.asks ? "" : card());
      put(find(".panel"), shown ? panel() : "");
      find(".box").hidden = !s.agent;
    }
    fillBox();
    if (data && !active.isConnected) {
      const name = data[0].replace(/[A-Z]/g, c => "-" + c.toLowerCase());
      (Array.from(frame.querySelectorAll(`[data-${name}="${CSS.escape(data[1])}"]`)).find(button => button.offsetWidth) || find(".thread"))?.focus({ preventScroll: true });
    }
    if (message) announce(message);
  }

  function fillBox() {
    const form = find(".box"), field = form.querySelector("textarea"), home = state.view === "home", s = state.sessions[target()];
    const text = home ? state.homeDraft : s.draft || "";
    if (field.value !== text) field.value = text;
    field.placeholder = home ? { message: `Write to @${projects[state.to].name}, in a new session`, task: `A task for @${projects[state.to].name}`, note: "A note for yourself" }[state.kind]
      : s.asks ? "Answer above, or draft your next message…" : "Ask a follow-up…";
    if (!home && s.agent) put(form.querySelector(".how"), `<span>${agents[s.agent].mark}${agents[s.agent].model}</span><span>${icon("shield")}Ask first</span>`);
    put(form.querySelector(".aim"), state.split && !home ? `<span><b>${state.target + 1}</b>${s.name}</span>` : "");
    form.querySelector(".send").disabled = !text.trim() || !home && !!s.asks;
    field.style.height = "auto";
    field.style.height = Math.min(field.scrollHeight, 120) + "px";
  }

  // MARK: What happens

  function show(id) {
    const s = state.sessions[id];
    Object.assign(state, { view: "session", id, project: s.project, split: state.split && pair().includes(id), focus: false });
    if (state.split) state.target = pair().indexOf(id);
    s.fresh = false;
    if (compact.matches) state.sidebar = false;
    if (phone.matches) state.panel = null;
  }
  function finish(id, changes) {
    const s = state.sessions[id], t = s.turns.at(-1);
    // Gone back or started over in the meantime.
    if (s.status !== "working" || !t) return;
    Object.assign(t, changes);
    Object.assign(s, { status: "done", asks: null, doing: "", ago: 0, fresh: !visible(id) });
  }
  function send(id, text, answer) {
    const s = state.sessions[id];
    s.turns.push({ you: text, at: clock(0), before: "", steps: ["Read the project"], says: "" });
    Object.assign(s, { status: "working", doing: "Reading the project", ago: 0, draft: "", reviewed: s.reviewed === "found" ? null : s.reviewed });
    if (state.card?.id === id) state.card = null;
    if (id === "chart" && /30.day/i.test(text) && !state.days30) {
      s.doing = "Editing UsageChart.tsx";
      later(1500, () => {
        finish(id, { steps: ["Edited UsageChart.tsx", "Edited dashboard.tsx", "Ran pnpm test usage"], worked: "31s", files: "2 files +7 −3", tests: "✓ 4 tests passed", says: "<p>Both views are in, with a switch above the chart. It remembers what you chose last.</p>" });
        Object.assign(state, { days30: true, month: true });
        if (!phone.matches && !state.split && state.id === id) state.panel = "browser";
        announce("Claude Code added the 30-day view.");
      });
    } else later(1300, () => { finish(id, { worked: "1s", ...(answer || { says: `<p>This is a demo, so no agent read your message. In omux, ${agents[s.agent].name} would be at work on it now, in <code>~/${projects[s.project].name}</code>.</p>` }) }); announce(agents[s.agent].name + " answered."); });
  }
  function start(project, text) {
    const id = "new" + ++state.made;
    state.sessions[id] = { name: text.split(/\s+/).slice(0, 4).join(" ").slice(0, 32), project, agent: "claude", status: "idle", ago: 0, context: "0 of 1M", used: 0, draft: "", turns: [], changes: [], helpers: [] };
    send(id, text);
    return id;
  }

  // The examples below the hero show the same decision as the window does.
  const approval = document.querySelector(".permission-example");
  const choices = approval.querySelectorAll("[data-decision-button]");
  function syncApproval() {
    const s = state.sessions.test, now = s.asks ? "reset" : s.status === "stopped" ? "deny" : "allow";
    if (approval.dataset.decision === now) return;
    approval.dataset.decision = now;
    approval.querySelector("#request-state").innerHTML = `<i class="led ${{ reset: "waiting", allow: "done", deny: "stopped" }[now]}"></i>${{ reset: "Needs you", allow: "Done", deny: "Stopped" }[now]}`;
    approval.querySelector("#example-result").textContent = { reset: "Try it: your answer shows in the demo too", allow: "Allowed once · 2 tests ran", deny: "Cancelled · No tests ran" }[now];
    for (const choice of choices) choice.hidden = (choice.dataset.decisionButton === "reset") === (now === "reset");
  }
  function decide(id, answer) {
    const s = state.sessions[id], t = s.turns.at(-1);
    if (id === "test" && answer === "reset") { state.sessions.test = sample().test; return "Codex needs your OK."; }
    if (!s.asks) return "";
    if (id === "maps") {
      const cache = answer === 0;
      s.asks = null; s.status = "working"; s.doing = "Writing MapStore.swift";
      later(1400, () => { finish(id, { steps: ["Read Sync.swift", "Asked where maps are kept", "Wrote MapStore.swift"], worked: "19s", files: "1 file +42", says: `<p>Maps are saved in the app’s ${cache ? "cache. If iOS clears one, the app offers to download it again." : "documents. A list under Settings shows each map with its size and deletes it."}</p>` });
        s.changes = [["MapStore.swift", "Sources", "U", 5, 0, `New file\n+/// Keeps downloaded maps for hikes without a signal.\n+struct MapStore {\n+  let folder = URL.${cache ? "cachesDirectory" : "documentsDirectory"}\n+  func save(_ map: MapFile) throws { try map.data.write(to: folder / map.name) }\n+}`]]; t.files = "1 file +5"; });
      return "Answered.";
    }
    s.asks = null;
    if (answer === "deny") { s.status = "stopped"; t.says = "<p>Stopped. The two new cases are in <code>billing.test.ts</code>, but they haven’t run.</p>"; return "Cancelled. No tests ran."; }
    s.status = "working"; s.doing = "Running pnpm test billing";
    later(1200, () => { finish(id, { steps: ["Read schedule.ts", "Edited billing.test.ts", "Ran pnpm test billing"], worked: "10s", files: "1 file +6 −2", tests: "2 tests failed", says: "<p>Both new cases fail: the schedule adds 30 days, so an invoice from January 31 lands on March 2. Should I use the last day of the next month instead?</p>" }); announce("Codex finished."); });
    return "Allowed. Codex runs the tests.";
  }
  for (const choice of choices) choice.addEventListener("click", () => {
    render(decide("test", choice.dataset.decisionButton));
    approval.querySelector("[data-decision-button]:not([hidden])").focus({ preventScroll: true });
  });

  const review = document.querySelector(".branch-review"), trees = document.querySelectorAll("[data-tree]");
  const excerpts = {
    chart: ["UsageChart.tsx", ["−  const requests = useRequests(\"today\")", "+  const requests = useRequests(days * 2)", "+  const [previous, current] = fillDays(requests, days)"], "Can we also test a week with no requests?"],
    test: ["billing.test.ts", ["−test(\"adds 30 days\", () => {", "+test(\"a leap year has one day more\", () => {", "+  expect(nextInvoice(\"2028-01-31\")).toBe(\"2028-02-29\")"], "Can we cover the next renewal in March, too?"]
  };
  for (const button of trees) button.addEventListener("click", () => {
    const id = button.dataset.tree, [name, lines, note] = excerpts[id];
    for (const tree of trees) tree.setAttribute("aria-pressed", tree === button);
    review.querySelector(".branch-head strong").textContent = name;
    review.querySelector("pre code").replaceChildren(...lines.map(text => Object.assign(document.createElement("span"), { className: text[0] === "+" ? "added" : "removed", textContent: text })));
    review.querySelector(".line-note p").textContent = note;
    review.querySelector("a").dataset.openSession = id;
  });

  for (const link of document.querySelectorAll("[data-open-session], [data-open-home]")) link.addEventListener("click", event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    state.split = false;
    if (link.dataset.openSession) { show(link.dataset.openSession); state.panel = "openDiff" in link.dataset ? "changes" : phone.matches ? null : "changes"; }
    else state.view = "home";
    render();
    demo.focus({ preventScroll: true });
  });

  const actions = {
    search: () => quickSwitch(),
    sidebar() { if (state.view === "home") { state.view = "session"; state.sidebar = true; } else if (state.focus) { state.focus = false; state.sidebar = true; } else state.sidebar = !state.sidebar; },
    home() { state.view = "home"; state.split = false; if (compact.matches) state.sidebar = false; return "Home"; },
    panel() { state.focus = false; state.panel = state.panel ? null : "changes"; },
    terminal() { state.terminal = !state.terminal; return state.terminal ? "Terminal" : "Chat"; },
    focus() { state.focus = !state.focus; },
    split() { state.split = !state.split; if (state.split) { state.view = "session"; state.id = "chart"; state.focus = false; state.target = 1; if (compact.matches) state.sidebar = false; } return state.split ? "Two sessions side by side" : ""; },
    approval() { state.sessions.test = sample().test; state.split = false; show("test"); return "Codex needs your OK."; },
    reset() { timers.forEach(clearTimeout); timers = []; state = initial(); if (phone.matches) state.panel = null; return "The demo starts over."; },
    dismiss() { state.card = null; },
    commit() { const s = session(); state.panel = phone.matches ? null : state.panel; state.card = { kind: "commit", id: state.id, title: s.turns[0].you.replace(/\.$/, "") }; },
    "commit-now"() { const s = session(); state.card = { kind: "committed", id: state.id, files: s.changes }; s.changes = []; s.reviewed = null; return "Committed."; },
    "commit-pr"() { actions["commit-now"](); state.card.pushed = "Pull request opened"; return "Pull request opened."; },
    uncommit() { session().changes = state.card.files; state.card = null; return "The commit is taken back."; },
    push() { state.card.pushed = "Pushed"; return "Pushed."; },
    "back-now"() { const s = session(), at = state.card.turn, went = { kind: "went", id: state.id, at: s.turns[at].at, turns: s.turns, changes: s.changes, days30: state.days30, status: s.status, draft: s.draft }; s.draft = s.turns[at].you; s.turns = s.turns.slice(0, at); s.changes = at ? s.changes : []; s.status = "idle"; s.reviewed = null; if (state.id === "chart") state.days30 = false; state.card = went; return "Went back."; },
    "back-undo"() { const s = session(), c = state.card; Object.assign(s, { turns: c.turns, changes: c.changes, status: c.status, draft: c.draft }); if (state.id === "chart") state.days30 = c.days30; state.card = null; return "Undone."; },
    review() { const s = session(), id = state.id; s.reviewed = "reading"; later(1500, () => { state.sessions[id].reviewed = s.review && id === "chart" && s.turns.length ? "found" : "clean"; state.file[id] = 0; announce("The review is done."); }); return "The other agent reads the changes."; },
    "send-findings"() { const s = session(), r = s.review; s.reviewed = null; send(state.id, `${agents[agents[s.agent].other].name} reviewed your changes and found ${r.findings.length} problems. Fix them.\n${r.findings.map((f, i) => `${i + 1}. ${f[0]}:${f[1]}: ${f[2]}`).join("\n")}`, { steps: ["Edited UsageChart.tsx", "Edited days.ts", "Ran pnpm test usage"], worked: "27s", says: r.fixed, files: r.after, tests: r.tests }); s.review = null; if (phone.matches) state.panel = null; },
    clear() { state.tasks = state.tasks.filter(task => !task.done); }
  };

  demo.addEventListener("click", event => {
    const button = event.target.closest("button"), pane = event.target.closest("[data-pane]");
    if (pane && state.split && state.target !== Number(pane.dataset.pane)) { state.target = Number(pane.dataset.pane); if (!button) return render(); }
    if (!button || button.disabled) return;
    const data = button.dataset, fromSearch = dialog.contains(button);
    if (fromSearch) dialog.close();
    if (data.action === "close" || button.classList.contains("send")) return;
    let message = "";
    if (data.action) { message = actions[data.action]() || ""; if (data.action === "search") return; }
    else if (data.open) show(data.open);
    else if (data.project) show(inProject(data.project)[0]);
    else if (data.filter) state.filter = data.filter;
    else if (data.panel) { state.focus = false; state.panel = data.panel === "chat" ? null : data.panel; }
    else if (data.answer) message = decide(data.for, data.answer);
    else if (data.choice) message = decide(data.for, Number(data.choice));
    else if (data.steps) state.open.has(data.steps) ? state.open.delete(data.steps) : state.open.add(data.steps);
    else if (data.back) state.card = { kind: "back", id: state.id, turn: Number(data.back) };
    else if (data.file) state.file[state.id] = Number(data.file);
    else if (data.finding) state.file[state.id] = session().changes.findIndex(file => file[0] === data.finding);
    else if (data.doc) state.doc = data.doc;
    else if (data.range) state.month = data.range === "30";
    else if (data.kind) state.kind = data.kind;
    else if (data.to) state.to = data.to;
    else if (data.settle) state.sessions[data.settle].fresh = false;
    else if (data.reply) { show(data.reply); render(); find(".box textarea").focus({ preventScroll: true }); return; }
    else if (data.start) { const task = state.tasks[data.start]; task.id = start(task.project, task.text); message = "An agent starts on it."; }
    else if (data.jump) { if (phone.matches) state.panel = null; state.terminal = false; render(); find(`[data-turn="${data.jump}"]`)?.scrollIntoView({ block: "nearest" }); return; }
    else return;
    render(message);
    if (state.card && data.action === "commit") find(".slot .title")?.focus({ preventScroll: true });
    if (data.finding) find(".finding")?.scrollIntoView({ block: "nearest" });
    if (button.closest("figcaption")) frame.scrollIntoView({ block: "nearest" });
    if (fromSearch) find(".thread").focus({ preventScroll: true });
  });

  function submit() {
    if (find(".send").disabled) return;
    if (state.view === "home") {
      const text = state.homeDraft.trim();
      state.homeDraft = "";
      if (state.kind === "note") state.homeNotes += "\n\n" + text;
      else if (state.kind === "task") state.tasks.unshift({ text, project: state.to });
      else { start(state.to, text); state.filter = "all"; }
      render();
      const thread = find(".thread");
      thread.scrollTop = thread.scrollHeight;
      return;
    }
    send(target(), state.sessions[target()].draft.trim());
    render();
    const thread = state.split ? find(`[data-pane="${state.target}"] .thread`) : find(".thread");
    thread.scrollTop = thread.scrollHeight;
  }
  demo.addEventListener("submit", event => { event.preventDefault(); submit(); });
  demo.addEventListener("input", event => {
    const field = event.target, data = field.dataset;
    if (field === search) return destinations();
    if (field.closest(".box")) { if (state.view === "home") state.homeDraft = field.value; else state.sessions[target()].draft = field.value; return fillBox(); }
    if (field.classList.contains("title")) state.card.title = field.value;
    if (data.notes === "home") state.homeNotes = field.value; else if (data.notes) state.notes[data.notes] = field.value;
    if (data.tick) state.ticks[data.tick] = field.checked;
    if (data.task) { state.tasks[data.task].done = field.checked; render(); }
  });
  demo.addEventListener("keydown", event => {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing && event.target.closest(".box") && event.target.matches("textarea")) { event.preventDefault(); submit(); }
    if (event.key === "Escape" && !dialog.open) {
      if (compact.matches && state.sidebar) { state.sidebar = false; render(); find('[data-action="sidebar"]').focus({ preventScroll: true }); }
      else if (state.card) { state.card = null; render(); }
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k" && !dialog.open) { event.preventDefault(); quickSwitch(); }
  });

  // MARK: Quick switch

  function destinations() {
    const items = [["action", "home", "Home", icon("home")], ...Object.entries(state.sessions).map(([id, s]) => ["open", id, `${esc(s.name)} <small>${projects[s.project].name}</small>`, s.agent ? agents[s.agent].mark : icon("terminal")]),
      ["action", "split", "Two sessions side by side", icon("split")]];
    const query = search.value.toLowerCase().trim(), results = find(".switch-results");
    results.innerHTML = items.filter(([, , title]) => title.toLowerCase().includes(query)).map(([key, id, name, symbol]) => `<button data-${key}="${id}">${symbol}<span>${name}</span></button>`).join("") || "<p>No matches</p>";
    results.scrollTop = 0;
  }
  function quickSwitch() { search.value = ""; destinations(); dialog.showModal(); search.focus(); }
  dialog.addEventListener("keydown", event => {
    const buttons = Array.from(dialog.querySelectorAll(".switch-results button"));
    if (event.key === "Enter" && event.target === search) buttons[0]?.click();
    if (!["ArrowUp", "ArrowDown"].includes(event.key)) return;
    event.preventDefault();
    (buttons[buttons.indexOf(event.target) + (event.key === "ArrowUp" ? -1 : 1)] || search).focus();
  });
  dialog.addEventListener("click", event => { if (event.target === dialog) dialog.close(); });

  function resize() {
    state.sidebar = !compact.matches;
    if (phone.matches) { state.panel = null; state.split = false; } else if (!state.panel) state.panel = "browser";
    render();
  }
  compact.addEventListener("change", resize);
  phone.addEventListener("change", resize);
  if (phone.matches) state.panel = null;
  render();
})();
