// A self-contained sample workspace. Only the bundled fixtures below go into HTML.
// Search and notes stay in memory. No terminals, provider requests or persistence.
(() => {
  "use strict";

  const demo = document.querySelector("#tour");
  const find = selector => demo.querySelector(selector);
  const frame = find(".window");
  const compact = matchMedia("(max-width: 959px)");
  const phone = matchMedia("(max-width: 759px)");
  const dialog = find("#quick-switch");
  const search = dialog.querySelector("input");
  const icon = name => `<svg aria-hidden="true"><use href="#${name}"/></svg>`;
  const dot = status => `<span class="led ${status}"></span>`;
  const logo = agent => `<span class="provider ${agent === "Claude Code" ? "claude" : ""}">${icon(agent === "Claude Code" ? "provider-claude" : "provider-openai")}</span>`;
  const labels = { working: "Working", waiting: "Needs you", done: "Done", stopped: "Denied" };
  const pages = {
    workspace: ["Workspace", "grid"], inbox: ["Inbox", "inbox"], agents: ["Agents", "people"],
    overview: ["Overview", "home"], board: ["Board", "board"], canvas: ["Canvas", "canvas"],
    notes: ["Notes", "note"], workflows: ["Workflows", "flow"]
  };
  const tools = {
    chat: ["Chat", "messages"], files: ["Files", "project"], diff: ["Changes", "changes"],
    browser: ["Browser", "browser"], split: ["Split", "split"]
  };
  const projects = {
    orbit: { name: "orbit-web", initials: "OW", sessions: ["chart", "test", "docs"], flow: "release",
      notes: "# Release checklist\n\n• Check the weekly chart on a fresh account.\n• Confirm February billing on a leap year.\n• Include the CSV example in the release notes." },
    studio: { name: "studio", initials: "ST", sessions: ["launch", "trailer"], flow: "campaign",
      notes: "# Studio notes\n\nTone: warm and direct. Keep each spot under 15 seconds.\n\nFirst screening on Friday. Check the portrait cut and the voiceover together." }
  };
  const samples = {
    chart: {
      name: "Usage chart", agent: "Claude Code", branch: "feat/usage", status: "working",
      prompt: "Add a weekly usage chart to the dashboard.",
      reply: "I added the seven-day view and a comparison with last week. I’m checking how it looks on a new account.",
      result: "The chart uses a rolling window. Empty days now show zero requests. The previous chart skipped them.",
      progress: "Running chart tests", path: "dashboard", command: "pnpm test usage",
      terminal: "✓ renders all seven days\n✓ compares to last week\n◌ checking empty states…",
      steps: ["Read dashboard.tsx", "Created UsageChart.tsx", "Updated the dashboard", "Started chart tests"],
      files: [
        ["UsageChart.tsx", 86, 12, `  export function UsageChart({ days }) {
-   const data = useRequests()
+   const data = useRequests(days)
+   const points = fillMissingDays(data)

    return (
-     <Chart data={data} />
+     <Chart data={points}
+       label="Weekly requests"
+       compare="previous" />
    )
  }`],
        ["dashboard.tsx", 14, 3, `  import { Summary } from './Summary'
+ import { UsageChart } from './UsageChart'

  export function Dashboard() {
    return (
      <main>
-       <Summary range="today" />
+       <Summary range="week" />
+       <UsageChart days={7} />
      </main>
    )
  }`]
      ]
    },
    test: {
      name: "Billing tests", agent: "Codex", branch: "fix/billing", status: "waiting",
      prompt: "Check invoicing at the end of February.",
      reply: "I added cases for both February 28 and February 29. The test command needs permission to run.",
      result: "The new cases check that January 31 rolls to the last day of February, including in leap years.",
      path: "billing", command: "pnpm test billing",
      steps: ["Read the billing schedule", "Added two date cases", "Requested permission to test"],
      files: [["billing.test.ts", 18, 1, `  describe('monthly invoices', () => {
-   it('adds 30 days', run)
+   it('handles February', () => {
+     expect(nextInvoice('2026-01-31'))
+       .toBe('2026-02-28')
+   })
+   it('handles leap years', () => {
+     expect(nextInvoice('2028-01-31'))
+       .toBe('2028-02-29')
+   })
  })`]]
    },
    docs: {
      name: "API docs", agent: "Claude Code", branch: "docs/reports", status: "done",
      prompt: "Document how to export a report.",
      reply: "Added a CSV example and the required date range to the API guide. The links and Markdown checks passed.",
      result: "The export example now specifies the file format, start date and end date in one request.",
      path: "docs/reports", command: "pnpm lint:docs", terminal: "✓ reports.md\n✓ links valid\n\nAll checks passed.",
      steps: ["Read the reports endpoint", "Updated the guide", "Checked example URLs"],
      files: [["reports.md", 24, 2, `  ## Export a report
- Choose a format.
+ Choose a start and end date.
+ Request a CSV with the format field.
+
+ GET /reports?format=csv
+   &start=2026-03-01
+   &end=2026-03-07`]]
    },
    launch: {
      name: "Launch copy", agent: "Codex", branch: "launch/copy", status: "done",
      prompt: "Write the opening lines for our coffee subscription launch.",
      reply: "I wrote two directions for the tasting invitation. Both use the same call to action so the team can compare the headlines.",
      result: "The new headline leads with the tasting experience. The invitation keeps one clear action and avoids a discount.",
      path: "tasting", command: "git status --short", terminal: "M  campaign/headlines.md\nM  campaign/email.md",
      steps: ["Read the creative brief", "Drafted headline options", "Wrote a tasting invitation"],
      files: [["headlines.md", 6, 1, "- Coffee for everyone\n+ Your next favorite roast\n+ Taste a different origin each Friday"],
              ["email.md", 14, 0, "+ Friday’s first cup is on us.\n+ Meet your neighborhood roaster.\n+ Reserve a tasting."]]
    },
    trailer: {
      name: "Episode 01", agent: "Claude Code", branch: "series/pilot", status: "working",
      prompt: "Give the pilot a sharper opening and end on a cliffhanger.",
      reply: "I opened on the empty station and moved the voicemail ahead of the train. I’m checking the timing against the shot list.",
      result: "The opening now has three beats across 30 seconds. The last beat reveals a voicemail with tomorrow’s date.",
      progress: "Checking shot timings", path: "screening/01", command: "cat shot-list.md",
      terminal: "00:00   The empty station\n00:08   A familiar voice\n00:22   The last train\n00:30   Cut to black",
      steps: ["Read the series bible", "Revised the dialogue", "Started the timing pass"],
      files: [["episode-01.md", 12, 5, "- A train arrives.\n+ The station clock stops at midnight.\n+ Her phone rings.\n+ Tomorrow’s date lights up the screen."]]
    }
  };
  const workflows = {
    release: { title: "Dashboard release", session: "chart", brief: "Ship the weekly report with tests and a migration note.",
      owners: ["Claude Code", "Codex", "Gemini", "Manual approval"],
      tasks: ["Plan the release", "Test the chart", "Write release notes", "Approve release"] },
    campaign: { title: "Marketing campaign", session: "launch", brief: "Invite remote workers to a Friday coffee tasting.",
      owners: ["Claude Code", "Codex", "Image & video", "Manual approval"],
      tasks: ["Set the offer", "Write launch copy", "Produce the ad", "Review campaign"] },
    drama: { title: "Short drama", session: "trailer", brief: "A courier gets a voicemail from tomorrow. Plan a 30-episode series.",
      owners: ["Claude Code", "Writing loop", "Music", "Manual approval"],
      tasks: ["Series bible", "Episode scripts × 30", "Series theme", "Review season"] }
  };
  const columns = ["Queued", "Working", "Review", "Done"];
  const followups = ["Review the changes", "Show the terminal output", "Preview the result"];
  const initial = () => ({
    project: "orbit", page: "session", session: "chart", pane: "browser", answer: "reset",
    sidebar: !compact.matches, file: 0, month: false, prompt: 0, compare: false, partner: null,
    notes: {}, saved: new Set(), replies: {}, selected: 1,
    flows: Object.fromEntries(Object.entries(projects).map(([id, p]) => [id, p.flow])),
    progress: {}
  });
  let state = initial();
  const current = () => samples[state.session];
  const project = () => projects[state.project];
  const flow = () => state.flows[state.project];
  const stages = () => state.progress[state.project + flow()] ??= [3, 1, 2, 0];
  const status = id => id === "test" ? { reset: "waiting", deny: "stopped", allow: "done" }[state.answer] : samples[id].status;
  const announce = message => { find("#demo-status").textContent = message; };
  const tag = (key, value, selected) => `data-${key}="${value}" aria-pressed="${value === selected}"`;
  const projectBadge = id => `<span class="initials ${id}">${projects[id].initials}</span>`;
  const stamp = id => `<span class="state ${status(id)}">${dot(status(id))}${labels[status(id)]}</span>`;
  function sessionButton(id, compactRow = false) {
    const sample = samples[id];
    return `<button class="session" ${tag("session", id, state.page === "session" && state.session)} title="${sample.name} · ${labels[status(id)]}">
      ${dot(status(id))}<span>${sample.name}${compactRow ? "" : `<small>${logo(sample.agent)}${sample.agent}${state.saved.has(id) ? icon("bookmark") : ""}</small>`}</span>
      <span class="sr">${labels[status(id)]}</span></button>`;
  }

  function chrome() {
    const session = state.page === "session";
    const global = ["workspace", "inbox", "agents"].includes(state.page);
    frame.classList.toggle("collapsed", !state.sidebar);
    frame.classList.toggle("project-view", !session);
    const covering = state.sidebar && compact.matches;
    find(".demo-work").inert = covering;
    find(".drawer-shade").hidden = !covering;
    find('[data-action="sidebar"]').setAttribute("aria-expanded", state.sidebar);
    find(".unread").hidden = state.answer !== "reset";
    find(".rail [data-page=inbox]").setAttribute("aria-label", state.answer === "reset" ? "Inbox, 1 pending approval" : "Inbox");
    for (const btn of demo.querySelectorAll(".rail [data-page]")) btn.setAttribute("aria-pressed", btn.dataset.page === state.page);
    find(".projects").innerHTML = Object.entries(projects).map(([id, p]) =>
      `<button ${tag("project", id, !global && state.project)} aria-label="${p.initials} · ${p.name}" title="${p.name}">${projectBadge(id)}</button>`).join("");
    find(".project-name").innerHTML = `${icon("project")}${project().name}${icon("chevron")}`;
    find(".project-tools").innerHTML = ["overview", "board", "canvas", "notes", "workflows"].map(id =>
      `<button ${tag("page", id, state.page)}>${icon(pages[id][1])}${pages[id][0]}</button>`).join("");
    find(".list-title span").textContent = project().sessions.length;
    find(".sessions").innerHTML = project().sessions.map(id => sessionButton(id)).join("");
    find(".compact-sessions").innerHTML = project().sessions.map(id => sessionButton(id, true)).join("");
    const parent = global ? `<button data-page="workspace"><img src="favicon.svg" alt="" width="23" height="23">omux</button>`
      : `<button data-page="overview">${projectBadge(state.project)}${project().name}</button>`;
    find(".location").innerHTML = `${parent}${icon("chevron")}${session ? dot(status(state.session)) : ""}
      <strong>${session ? current().name : pages[state.page][0]}</strong>
      ${session ? `<span class="branch-name">${icon("branch")}${current().branch}</span>` : ""}`;
    find(".demo-tabs").innerHTML = session ? Object.entries(tools).map(([id, [label, symbol]]) =>
      `<button ${tag("pane", id, state.pane)} aria-label="${label}" title="${label}">${icon(symbol)}<span>${label}</span></button>`).join("")
      : `<button data-session="${state.session}">${icon("messages")}Back to chat</button>`;
  }

  function permission() {
    if (state.answer !== "reset") return `<div class="decision">${stamp("test")}
      ${state.answer === "allow" ? "2 tests passed" : "No tests ran"}<button data-answer="reset">Try again</button></div>`;
    return `<div class="request">
      <strong>Allow Codex to run this command?</strong>
      <code>$ pnpm test billing</code>
      <div><button data-answer="allow" class="accept">Allow</button><button data-answer="deny">Deny</button></div>
    </div>`;
  }

  function terminal() {
    if (state.session !== "test") return current().terminal;
    return { reset: "Waiting for your approval…", deny: "Permission denied. No tests ran.",
      allow: "✓ handles February\n✓ handles leap years\n\n2 tests passed." }[state.answer];
  }

  function conversation() {
    const s = current(), id = state.session;
    const saved = state.saved.has(id);
    const sent = state.replies[id];
    return `<section class="conversation" aria-label="Sample conversation">
      <div class="thread-body" tabindex="0" role="region" aria-label="Prompt cards">
        <div class="thread-meta"><span>Started 10:24 AM</span>·<span>${sent === undefined ? "1 turn" : "2 turns"}</span><span>${logo(s.agent)}${s.agent}</span></div>
        <article class="turn">
          <h2>${s.prompt}<time>10:24 AM</time></h2>
          <div class="turn-work">
            <p>${s.reply}</p>
            <div class="edits">${s.files.map(([name, added, removed], i) => `<button data-file="${i}" title="Inspect ${name} changes">
              <span class="edit-badge">edit</span><span>${name}</span><b>+${added}</b><em>−${removed}</em>${icon("chevron")}</button>`).join("")}</div>
            ${id === "test" ? permission() : `<button class="run-line" data-pane="split">
              <span>Bash</span><code>${s.command}</code>${icon("terminal")}</button>`}
            <div class="activity">${stamp(id)}<span>${s.progress || (id === "test" && state.answer === "reset" ? "Permission requested" : "Worked for 24s")}</span></div>
          </div>
          <div class="turn-footer">
            <details><summary>${s.steps.length} steps</summary><ol>${s.steps.map(line => `<li>${line}</li>`).join("")}</ol></details>
            <button class="save" data-action="save" title="Bookmark prompt" aria-label="Bookmark prompt" aria-pressed="${saved}">${icon("bookmark")}</button>
          </div>
        </article>
        ${sent !== undefined ? `<article class="turn followup"><h2>${followups[sent]}</h2>
          <div class="turn-work"><p>${[s.result, terminal(), "The sample preview is open in Browser."][sent]}</p>
          <button data-pane="${["diff","split","browser"][sent]}">Open ${["changes","shell","browser"][sent]} ${icon("arrow")}</button></div></article>` : ""}
      </div>
      <div class="composer">
        ${state.pane === "split" ? `<div class="receiver">${dot(status(id))}${s.name}</div>` : ""}
        <label><select id="suggestion" aria-label="Choose a sample follow-up">${followups.map((text, i) =>
          `<option value="${i}" ${i === state.prompt ? "selected" : ""}>${text}</option>`).join("")}</select>${icon("chevron")}</label>
        <div class="compose-tools"><span>${logo(s.agent)}${s.agent}</span><span>${icon("shield")}Default</span>
          <button id="follow-up" data-action="send" aria-label="Send sample follow-up" title="Send sample follow-up">${icon("arrow")}</button>
        </div>
      </div>
    </section>`;
  }

  function website() {
    const other = {
      test: ["Next invoice", "$29.00", "February 28 · Starter plan", "Your billing cycle starts on the last day of each month."],
      docs: ["Developer guide", "Export a report", "Choose the start and end dates, then request a CSV file.", "GET /reports?format=csv"],
      launch: ["Friday tastings", "Your next favorite roast", "Meet your neighborhood roaster.", "First cup on us."],
      trailer: ["Episode 01", "The last train", "The station clock stops at midnight.", "Her phone rings. Tomorrow’s date lights up the screen."]
    }[state.session];
    const month = state.month;
    const line = month ? "M0 118 18 99 28 110 45 89 56 92 71 56 85 67 92 51 103 76 121 64 130 81 149 53 165 42 180 60 196 51 217 43 230 54 244 25 263 42 279 17 293 29 310 14 320 18"
      : "M0 116 9 103 17 110 26 96 34 100 43 78 52 86 60 71 68 78 77 95 85 93 94 80 102 81 111 66 120 53 128 62 137 65 145 54 154 69 162 79 171 76 179 82 188 55 197 60 205 52 214 65 222 68 231 58 239 34 248 45 256 40 265 50 273 41 282 24 291 34 299 30 308 14 320 22";
    const points = month ? ["1", "7", "14", "21", "30"] : ["Mon", "Wed", "Fri", "Sun"];
    return `<div class="url-bar">${dot("done")}localhost:3000/${current().path}</div>
      <div class="web-preview ${state.project}">
        <div class="site-name"><i></i>${state.project === "orbit" ? "Orbit" : "Studio"}
          ${other ? "" : `<div><button ${tag("range", "7", month ? "30" : "7")}>7d</button><button ${tag("range", "30", month ? "30" : "7")}>30d</button></div>`}
        </div>
        ${other ? `<div class="chart-title">${other[0]}</div><strong>${other[1]}</strong><p>${other[2]}</p><p>${other[3]}</p>` : `
          <div class="chart-title">${month ? "Requests this month" : "Requests this week"}</div>
          <div class="metric">${month ? "108,241" : "24,806"} <span>↗ ${month ? "24.8%" : "18.2%"}</span></div>
          <svg viewBox="0 0 320 144" preserveAspectRatio="none" class="plot" role="img" aria-label="Requests trending up over ${month ? "30" : "7"} days">
            <defs><linearGradient id="area" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#6cfad0" stop-opacity=".36"/><stop offset="1" stop-color="#6cfad0" stop-opacity="0"/></linearGradient></defs>
            <path d="M0 20H320M0 65H320M0 110H320" stroke="#ffffff20" stroke-dasharray="3 5"/>
            <path d="${line}V144H0Z" fill="url(#area)"/><path d="${line}" stroke="#7dedd1" stroke-width="2" vector-effect="non-scaling-stroke"/>
          </svg>
          <div class="axis">${points.map(day => `<span>${day}</span>`).join("")}</div>
          <div class="endpoints"><strong>Top endpoints</strong>
          ${["/api/events", "/api/reports", "/api/billing"].map((name, i) => `<div><code>${name}</code><span>${(month ? ["62,110","29,204","16,927"] : ["14,216","7,128","3,462"])[i]}</span></div>`).join("")}</div>`}
      </div>`;
  }

  function secondSession() {
    const ids = project().sessions;
    // Keep the same pair when switching which pane receives the prompt.
    return state.partner || (state.session === ids[0] ? ids[1] : ids[0]);
  }

  function splitPane() {
    const id = secondSession(), peer = samples[id];
    const tabs = `<div class="split-tabs">
      <button ${tag("compare","shell",state.compare ? "agent" : "shell")}>${icon("terminal")}Shell</button>
      <button ${tag("compare","agent",state.compare ? "agent" : "shell")}>${logo(peer.agent)}${peer.name}</button>
    </div>`;
    if (!state.compare) return tabs + `<pre id="sample-shell"><b>~/${project().name}</b> ${current().branch}\n$ ${current().command}\n\n${terminal()}\n\n$ <i></i></pre>`;
    return tabs + `<div class="peer">
      <div class="thread-meta">${stamp(id)}<span>${logo(peer.agent)}${peer.agent}</span></div>
      <article class="turn"><h2>${peer.prompt}</h2><div class="turn-work"><p>${peer.reply}</p>
        ${id === "test" ? permission() : `<div class="activity">${icon("code")}${peer.files[0][0]}</div>`}
      </div></article>
      <button class="review-link" data-action="swap">Focus ${peer.name} ${icon("arrow")}</button>
    </div>`;
  }

  function inspector() {
    const s = current();
    if (state.pane === "browser") return website();
    if (state.pane === "split") return splitPane();
    const files = state.pane === "files";
    const [name, , , patch] = s.files[state.file];
    const lines = patch.replaceAll("&", "&amp;").replaceAll("<", "&lt;").split("\n");
    const visible = files ? lines.filter(line => !line.startsWith("-")) : lines;
    return `<div class="code-files">
      <strong>${files ? project().name : "Changes"} <small>${files ? s.branch : "vs HEAD"}</small></strong>
      ${s.files.map(([file, add, sub], i) => `<button ${tag("source", i, state.file)}>${icon("code")}${file}${files ? "" : `<b>+${add}</b><em>−${sub}</em>`}</button>`).join("")}
      </div><div class="source-title">${icon("code")}<span id="file-name">${name}</span> <small>${files ? "Source" : "Diff"}</small></div>
      <pre id="sample-patch" aria-label="Sample ${files ? "file" : "diff"}">${visible.map((line, i) => `<span class="${files ? "" : line[0] === "+" ? "add" : line[0] === "-" ? "remove" : ""}"><i>${i + 1}</i>${files ? line.slice(2) : line}</span>`).join("")}</pre>
      <button class="review-link" data-pane="${files ? "diff" : "files"}">${files ? "Review changes" : "Open file"} ${icon("arrow")}</button>`;
  }

  function projectScreen() {
    const page = state.page;
    const header = `<div class="page-heading"><h2>${page === "overview" ? project().name : pages[page][0]}</h2><small>Demo</small></div>`;
    const row = (id, title = samples[id].name) => `<button class="item" data-session="${id}">
      ${logo(samples[id].agent)}<span>${title}<small>${samples[id].agent} · ${samples[id].branch}</small></span>${stamp(id)}${icon("chevron")}</button>`;
    if (page === "inbox") return header + `<h3>Permissions</h3>
      <div class="inbox-card">${row("test")}${permission()}</div>
      <h3>Bookmarked prompts</h3>${Array.from(state.saved, id => row(id, samples[id].prompt)).join("") || "<p>Bookmark a prompt in a session to find it here.</p>"}`;
    if (page === "agents") return header + `<h3>Across projects</h3>${Object.keys(samples).map(id => row(id)).join("")}`;
    if (page === "workspace" || page === "overview") {
      const ids = page === "workspace" ? Object.keys(projects) : [state.project];
      return header + `<div class="shortcuts">
        <button data-page="inbox">${icon("inbox")}${state.answer === "reset" ? "1 approval" : "Inbox clear"}</button>
        <button data-page="agents">${icon("people")}2 working</button>
        <button data-page="workflows">${icon("flow")}Workflows</button>
        </div>${ids.map(id => `<h3>${projects[id].name}</h3>${projects[id].sessions.map(key => row(key)).join("")}`).join("")}`;
    }
    if (page === "notes") return header + `<div class="note-name">${icon("note")}notes-omux.md</div>
      <textarea aria-label="Edit sample project notes" autocomplete="off" spellcheck="false"></textarea>
      <p>Try editing the note. This demo keeps it until you reset or reload.</p>`;
    if (page === "workflows") return header + `<h3>Sample templates</h3>
      <p>Open a template to explore its tasks on the canvas.</p>
      ${Object.entries(workflows).map(([key, flow]) => `<button class="item" data-flow="${key}">
        ${icon("flow")}<span>${flow.title}<small>${flow.brief}</small></span>${icon("chevron")}</button>`).join("")}`;

    const data = workflows[flow()];
    const index = state.selected;
    const board = page === "board";
    const task = i => `<button class="job" ${tag("task", i, index)} draggable="${board}">
      <span>${dot(["queued", "working", "waiting", "done"][stages()[i]])}${columns[stages()[i]]}</span>
      <strong>${data.tasks[i]}</strong><small>${data.owners[i]}</small></button>`;
    const layout = board ? columns.map((col, n) => `<div class="lane" data-column="${n}">
      <strong>${col}</strong>${data.tasks.map((_, i) => stages()[i] === n ? task(i) : "").join("")}</div>`).join("")
      : `<svg class="connectors" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">
        <path d="M18 50C35 50 30 25 50 25S65 50 82 50M18 50C35 50 30 75 50 75S65 50 82 50"/></svg>${data.tasks.map((_, i) => task(i)).join("")}`;
    return `<div class="flow-head"><button data-page="workflows">${icon("flow")}${data.title}${icon("chevron")}</button>
      <div>${["canvas","board"].map(id => `<button ${tag("page", id, page)}>${icon(pages[id][1])}${pages[id][0]}</button>`).join("")}</div></div>
      <p>${data.brief}</p>
      <div class="${board ? "demo-board" : "demo-canvas"}">${layout}</div>
      <div class="task-info"><strong>${data.tasks[index]}</strong>
        <label>Move to<select id="task-stage">${columns.map((col,i) => `<option value="${i}" ${stages()[index] === i ? "selected" : ""}>${col}</option>`).join("")}</select></label></div>
      <p>${board ? "Drag a task between columns or select it to change its status." : "Select a task to change its status. Switch to Board to see the same tasks."}</p>`;
  }

  function render(message = "") {
    syncApproval();
    const active = document.activeElement;
    const key = active?.closest("#tour button")?.matches(":focus-visible") && Object.keys(active.dataset)[0];
    const open = find(".turn details")?.open;
    const scroll = find(".thread-body")?.scrollTop;
    chrome();
    const chat = state.page === "session";
    const work = find(".workbench");
    work.dataset.paneView = state.pane;
    work.innerHTML = chat ? conversation() + `<section class="inspector ${state.pane}" aria-label="Sample session tools">${inspector()}</section>`
      : `<div class="project-screen ${state.page}">${projectScreen()}</div>`;
    if (chat && message === "tool") {
      find(".turn details").open = open;
      find(".thread-body").scrollTop = scroll;
    }
    if (state.page === "notes") find("textarea").value = state.notes[state.project] ?? project().notes;
    if (key && !active.isConnected) {
      const matches = frame.querySelectorAll(`[data-${key}="${active.dataset[key]}"]`);
      Array.from(matches).find(btn => btn.offsetWidth)?.focus({preventScroll: true});
    }
    announce(message && message !== "tool" ? message : chat ?
      `${current().name}. ${labels[status(state.session)]}. ${tools[state.pane][0]}` : pages[state.page][0]);
  }

  function destinations() {
    const results = find(".switch-results");
    const items = [
      ...Object.entries(projects).map(([id, p]) => ["project", id, p.name, icon("project")]),
      ...Object.entries(samples).map(([id, s]) => ["session", id, s.name + " · " + s.agent, logo(s.agent)]),
      ...Object.entries(pages).map(([id, [name, symbol]]) => ["page", id, name, icon(symbol)])
    ];
    const query = search.value.toLowerCase().trim();
    results.innerHTML = items.filter(([, , title]) => title.toLowerCase().includes(query))
      .map(([key, id, name, mark]) => `<button data-${key}="${id}">${mark}${name}</button>`).join("") || "<p>No matches</p>";
    results.scrollTop = 0;
  }

  function quickSwitch() {
    search.value = "";
    destinations();
    dialog.showModal();
    search.focus();
  }
  search.addEventListener("input", destinations);
  dialog.addEventListener("keydown", event => {
    const buttons = Array.from(dialog.querySelectorAll(".switch-results button"));
    if (event.key === "Enter" && event.target === search) buttons[0]?.click();
    if (!["ArrowUp", "ArrowDown"].includes(event.key)) return;
    event.preventDefault();
    const i = buttons.indexOf(event.target);
    (buttons[i + (event.key === "ArrowUp" ? -1 : 1)] || search).focus();
  });
  dialog.addEventListener("click", event => { if (event.target === dialog) dialog.close(); });
  demo.addEventListener("keydown", event => {
    if (event.key === "Escape" && !dialog.open && compact.matches && state.sidebar) {
      state.sidebar = false;
      chrome();
      find('[data-action="sidebar"]').focus({preventScroll: true});
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k" && !dialog.open) {
      event.preventDefault();
      quickSwitch();
    }
  });

  function showSession(id) {
    state.session = id;
    state.project = Object.keys(projects).find(key => projects[key].sessions.includes(id));
    state.page = "session";
    state.file = state.prompt = 0;
    state.compare = false;
    state.partner = null;
    if (phone.matches) state.pane = "chat";
    if (compact.matches) state.sidebar = false;
  }
  function move(index, stage) {
    state.selected = index;
    stages()[index] = stage;
    render(workflows[flow()].tasks[index] + " moved to " + columns[stage]);
  }

  // The examples below the hero use the same sessions and decisions as the workspace.
  const approval = document.querySelector(".permission-example");
  const choices = approval.querySelectorAll("[data-decision-button]");
  const outcomes = { reset: "Try a sample approval", allow: "Allowed · 2 tests passed", deny: "Denied · No tests ran" };
  function syncApproval() {
    if (approval.dataset.decision === state.answer) return;
    approval.dataset.decision = state.answer;
    approval.querySelector("#request-state").innerHTML = dot(status("test")) + labels[status("test")];
    approval.querySelector("#example-result").textContent = outcomes[state.answer];
    for (const choice of choices) {
      choice.hidden = (choice.dataset.decisionButton === "reset") === (state.answer === "reset");
    }
  }

  function decide(answer, inSession) {
    state.answer = answer;
    render(answer === "reset" ? "Codex needs your approval." : outcomes[answer]);
    const next = answer === "reset" ? "allow" : "reset";
    const target = inSession ? find(`[data-answer=${next}]`) : approval.querySelector(`[data-decision-button=${next}]`);
    target.focus({preventScroll: true});
  }
  for (const choice of choices) choice.addEventListener("click", () => decide(choice.dataset.decisionButton, false));

  const review = document.querySelector(".branch-review");
  const trees = document.querySelectorAll("[data-tree]");
  function previewBranch(id) {
    for (const button of trees) button.setAttribute("aria-pressed", button.dataset.tree === id);
    const [name, , , patch] = samples[id].files[0];
    review.querySelector(".branch-head strong").textContent = name;
    const changes = patch.split("\n").filter(line => /^[+-]/.test(line)).slice(0, 3);
    review.querySelector("pre code").replaceChildren(...changes.map(line => {
      const row = document.createElement("span");
      row.className = line.startsWith("+") ? "added" : "removed";
      row.textContent = line.replace(/^-/, "−");
      return row;
    }));
    review.querySelector(".line-note p").textContent = id === "chart"
      ? "Can we also test a week with no requests?"
      : "Can we cover the next renewal in March, too?";
    review.querySelector("a").dataset.openSession = id;
  }
  for (const button of trees) button.addEventListener("click", () => previewBranch(button.dataset.tree));

  const examples = document.querySelectorAll("[data-example]");
  const preview = document.querySelector("#workflows .workflow");
  function previewWorkflow(id) {
    for (const button of examples) button.setAttribute("aria-pressed", button.dataset.example === id);
    const data = workflows[id];
    preview.querySelector(".workflow-bar strong").textContent = data.title;
    preview.querySelectorAll(".step").forEach((card, index) => {
      card.querySelector("strong").textContent = data.tasks[index];
      card.querySelector(".step-owner").textContent = data.owners[index];
    });
    preview.querySelector("[data-open-flow]").dataset.openFlow = id;
  }
  for (const button of examples) button.addEventListener("click", () => previewWorkflow(button.dataset.example));
  previewWorkflow("release");

  for (const link of document.querySelectorAll("[data-open-session], [data-open-flow]")) {
    link.addEventListener("click", event => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const id = link.dataset.openFlow;
      if (id) {
        showSession(workflows[id].session);
        state.flows[state.project] = id;
        state.page = preview.querySelector(".workflow-body").dataset.view;
        state.selected = 1;
      } else {
        showSession(link.dataset.openSession);
        if (link.hasAttribute("data-open-diff")) state.pane = "diff";
        else if (!phone.matches) state.pane = "split";
      }
      render();
      demo.focus({preventScroll: true});
    });
  }
  demo.addEventListener("click", event => {
    const btn = event.target.closest("button");
    if (!btn) return;
    const data = btn.dataset;
    const action = data.action;
    const fromSearch = dialog.contains(btn);
    if (fromSearch) dialog.close();
    if (action === "close") return;
    if (action === "search") return quickSwitch();
    if (data.compare || action === "swap") {
      if (action === "swap") {
        const previous = state.session;
        showSession(secondSession());
        state.partner = previous;
        state.pane = phone.matches ? "chat" : "split";
      }
      state.compare = action === "swap" || data.compare === "agent";
      render("tool");
      return;
    }
    if (action === "sidebar") {
      state.sidebar = !state.sidebar;
      chrome();
      return;
    }
    if (action === "save") {
      if (state.saved.has(state.session)) state.saved.delete(state.session);
      else state.saved.add(state.session);
      btn.setAttribute("aria-pressed", state.saved.has(state.session));
      chrome();
      announce(state.saved.has(state.session) ? "Saved to Inbox" : "Bookmark removed");
      return;
    }
    if (data.answer) return decide(data.answer, true);
    if (data.task) {
      state.selected = Number(data.task);
      const info = find(".task-info");
      info.querySelector("strong").textContent = workflows[flow()].tasks[state.selected];
      find("#task-stage").value = stages()[state.selected];
      for (const job of demo.querySelectorAll(".job")) job.setAttribute("aria-pressed", job === btn);
      return;
    }
    if (action === "send") {
      state.replies[state.session] = state.prompt;
      state.compare = false;
      if (!phone.matches) state.pane = ["diff", "split", "browser"][state.prompt];
      render("Sample follow-up answered");
      const body = find(".thread-body");
      body.scrollTop = body.scrollHeight;
      return;
    }
    if (data.pane || data.file || data.source || data.range) {
      if (data.pane) {
        const closeSplit = !phone.matches && data.pane === "split" && state.pane === "split" && btn.closest(".demo-tabs");
        state.pane = closeSplit ? "browser" : data.pane;
        state.compare = false;
      }
      if (data.file) state.pane = "diff";
      if (data.file || data.source) state.file = Number(data.file ?? data.source);
      if (data.range) state.month = data.range === "30";
      render("tool");
      return;
    }
    if (data.page || data.flow) {
      state.page = data.page || "canvas";
      if (data.flow) {
        state.flows[state.project] = data.flow;
        state.selected = 1;
      }
      if (compact.matches) state.sidebar = false;
    }
    if (data.session) showSession(data.session);
    if (data.project) showSession(projects[data.project].sessions[0]);
    if (action === "approval") {
      state.answer = "reset";
      showSession("test");
    }
    if (action === "reset") {
      state = initial();
      if (phone.matches) state.pane = "chat";
    }
    render();
    if (btn.closest("figcaption")) frame.scrollIntoView({block: "nearest"});
    if (fromSearch) find(".workbench").focus({preventScroll: true});
  });

  demo.addEventListener("input", event => {
    if (event.target.matches("textarea")) state.notes[state.project] = event.target.value;
  });
  demo.addEventListener("change", event => {
    if (event.target.id === "suggestion") state.prompt = Number(event.target.value);
    if (event.target.id === "task-stage") {
      move(state.selected, Number(event.target.value));
      find("#task-stage").focus({preventScroll: true});
    }
  });
  let dragging;
  demo.addEventListener("dragstart", event => {
    const job = event.target.closest(".demo-board .job");
    if (!job) return;
    dragging = Number(job.dataset.task);
    event.dataTransfer.setData("text/plain", job.textContent);
    event.dataTransfer.effectAllowed = "move";
  });
  demo.addEventListener("dragover", event => {
    const lane = event.target.closest(".lane");
    if (!lane || dragging === undefined) return;
    event.preventDefault();
    lane.classList.add("target");
  });
  demo.addEventListener("dragleave", event => {
    const lane = event.target.closest(".lane");
    if (lane && !lane.contains(event.relatedTarget)) lane.classList.remove("target");
  });
  demo.addEventListener("drop", event => {
    const lane = event.target.closest(".lane");
    if (!lane || dragging === undefined) return;
    event.preventDefault();
    move(dragging, Number(lane.dataset.column));
    dragging = undefined;
  });
  demo.addEventListener("dragend", () => {
    dragging = undefined;
    for (const lane of demo.querySelectorAll(".lane.target")) lane.classList.remove("target");
  });

  function resize() {
    state.sidebar = !compact.matches;
    if (phone.matches) state.pane = "chat";
    else if (state.pane === "chat") state.pane = "browser";
    render();
  }
  compact.addEventListener("change", resize);
  phone.addEventListener("change", resize);
  resize();
})();
