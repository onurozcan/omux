import WebKit
import XCTest
@testable import omux
@testable import OmuxCore

/// The transcript page draws text that agents, tools and other machines wrote. None of it may
/// become markup. The page's clicks act for the user: a form of class info-form adds an MCP
/// server, which is a command that runs, and an element with data-manage types a command into
/// the session. Markup that reached the page could carry those and cover the page with a
/// style, so that the next click anywhere did it. The page is loaded here as the app loads it.
@MainActor
final class TranscriptPageTests: XCTestCase {
    private final class Page: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
        /// User actions are separate from page lifecycle notifications.
        var messages: [[String: Any]] = []
        let ready = XCTestExpectation(description: "the transcript bridge is ready")
        var loaded: (() -> Void)?

        override init() {
            super.init()
            view.configuration.userContentController.add(self, name: "omux")
            view.navigationDelegate = self
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            switch body["type"] as? String {
            case "ready": ready.fulfill()
            case "rendered": break
            default: messages.append(body)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?() }

        /// Runs `script`, which must end in a string, and returns that string.
        func run(_ script: String) async -> String {
            await withCheckedContinuation { continuation in
                view.evaluateJavaScript(script) { result, error in
                    continuation.resume(returning: result as? String ?? "failed: \(String(describing: error))")
                }
            }
        }

        func render(_ body: String) async {
            let drawn = await run("omux.setTheme({cards: true}); omux.render(\(body)); 'drawn'")
            XCTAssertEqual(drawn, "drawn")
        }

        /// How many elements of the conversation match `selector`.
        func count(_ selector: String) async -> Int {
            let selector = String(decoding: try! JSONEncoder().encode(selector), as: UTF8.self)
            return Int(await run("String(document.querySelectorAll(\(selector)).length)")) ?? -1
        }
    }

    /// The page from the sources; skipped where WebKit can't bring it up.
    private func loadPage() async throws -> Page {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/transcript", isDirectory: true)
        let page = Page()
        let loaded = XCTestExpectation(description: "the page loads")
        page.loaded = { loaded.fulfill() }
        page.view.loadFileURL(folder.appendingPathComponent("transcript.html"), allowingReadAccessTo: folder)
        guard await XCTWaiter().fulfillment(of: [loaded], timeout: 20) == .completed else { throw XCTSkip("WebKit didn't load the page here") }
        await fulfillment(of: [page.ready], timeout: 3)
        return page
    }

    private func object(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    /// What the app hands `omux.render`, around the blocks.
    private func body(blocks: String, status: String = "null") -> String {
        "{\"blocks\":\(blocks),\"session\":\"\(UUID().uuidString)\",\"name\":\"t\",\"truncated\":false,\"agents\":[],\"git\":false,\"status\":\(status)}"
    }

    private func body(of blocks: [ChatBlock]) throws -> String {
        let encoded = try blocks.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: ",")
        return body(blocks: "{\"full\":true,\"total\":\(blocks.count),\"blocks\":[\(encoded)]}")
    }

    func testTurnCountsOnlyCompletedTestBundlesAndExcludesSkips() async throws {
        let page = try await loadPage()
        let output = """
        Test Suite 'All tests' started at 11:10.
        Test Suite 'Child' passed at 11:11.
            Executed 5 tests, with 0 failures
        Test Suite 'All tests' passed at 11:12.
            Executed 8 tests, with 2 tests skipped and 0 failures
        Test Suite 'All tests' started at 11:13.
        Test Suite 'All tests' passed at 11:14.
            Executed 3 tests, with 0 failures
        """
        for (sample, expected) in [
            (output, "✓ 9 tests passed"),
            (output + "\nTest Suite 'All tests' started at 11:15.", ""),
            (output.replacingOccurrences(of: "0 failures", with: "1 failure"), "Tests failed")
        ] {
            let input = try body(of: [
                .init(id: 0, kind: .user, text: "Test"),
                .init(id: 1, kind: .tools, text: "", tools: [
                    .init(id: "1", name: "Bash", detail: "swift test", result: "", output: sample)
                ]),
                .init(id: 2, kind: .assistant, text: "100 tests passed")
            ])
            let badge = await page.run("""
                omux.setTheme({cards:true,readingMode:'review'}); omux.render(\(input));
                document.querySelector('.test-pass, .test-fail')?.textContent || ''
                """)
            XCTAssertEqual(badge, expected)
        }
    }

    func testDeclinedEditShowsTheReasonInsteadOfAChange() async throws {
        let page = try await loadPage()
        let input = try body(of: [
            .init(id: 0, kind: .user, text: "Try an edit"),
            .init(id: 1, kind: .tools, text: "", tools: [
                .init(id: "1", name: "edit", detail: "Write", result: "Failed", output: "Cancelled by user",
                      isError: true, old: "a", new: "b", path: "test.txt")
            ])
        ])
        await page.render(input)
        let reason = await page.run("document.querySelector('.output.error')?.textContent")
        XCTAssertEqual(reason, "Cancelled by user")
        let diffCounts = await page.count(".add, .del")
        XCTAssertEqual(diffCounts, 0)
    }

    func testDelegatedToolsAndRevealingFoldedSearchResults() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const agents = [{id:'c',description:'Review files',activity:'Running',finished:false},
                              {id:'g',gemini:true,description:'researcher',activity:'Completed',finished:true}];
              const blocks = [
                {id:0,kind:'user',text:'First'},
                {id:1,kind:'tools',tools:[{id:'tool1',name:'Agent',detail:'Review files'}]},
                {id:2,kind:'assistant',text:'Match'},
                {id:3,kind:'user',text:'Second'},
                {id:4,kind:'tools',tools:[{id:'g',name:'think',detail:'Delegating'}]},
                {id:5,kind:'user',text:'Third'}];
              omux.render({session:'one',agents,blocks:{full:true,total:blocks.length,blocks}});
              const heads = document.querySelectorAll('.turn-head');
              if (!heads[0].querySelector('[data-agent="c"]') || !heads[1].querySelector('[data-agent="g"]') ||
                  heads[2].querySelector('[data-agent]')) return 'agent on wrong turn';
              if (!heads[0].classList.contains('turn-folded')) return 'not folded';
              if (omux.reveal(2,'old') || omux.reveal(42,'one')) return 'stale';
              if (!omux.reveal(2,'one') || heads[0].classList.contains('turn-folded')) return 'still folded';
              heads[1].querySelector('[data-agent="g"]').click();
              return 'ok';
            })()
            """)
        XCTAssertEqual(result, "ok")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(page.messages.last?["id"] as? String, "g")
    }

    func testPromptControlsAndAgentLinksInANarrowPane() async throws {
        let page = try await loadPage()
        page.view.setFrameSize(NSSize(width: 293, height: 540))
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const agents = [{codex:true, id:'child', description:'<b>Review</b>', activity:'Running', finished:false}];
              const blocks = [{id:0,kind:'user',text:'A multiline prompt to fit the pane',time:123456789,agentIDs:['child']},
                              {id:1,kind:'assistant',text:'One\\n\\nTwo'}, {id:2,kind:'user',text:'Another'}];
              omux.render({session:'my-tab',agents,blocks:{full:true,total:3,blocks}});
              const head = document.querySelector('.turn-head');
              const chip = head.querySelector('.turn-agents button');
              const bar = head.querySelector('.actions');
              const rect = bar.getBoundingClientRect();
              const bounds = head.getBoundingClientRect();
              if (rect.top < bounds.top || rect.right > bounds.right || rect.left < head.querySelector('.bubble').getBoundingClientRect().right) return 'overlap';
              if (head.querySelector('.turn-agents b') || document.querySelectorAll('[data-agent]').length !== 1) return 'agent';
              if (parseFloat(getComputedStyle(document.querySelector('.body p')).marginBottom) > 5) return 'gap';
              chip.click();
              for (const act of ['quote','resend','copy','reuse']) {
                const button = bar.querySelector('[data-act=' + act + ']');
                if (!button.getAttribute('aria-label')) return 'label';
                button.click();
              }
              if (!bar.querySelector('.copied svg') || head.classList.contains('turn-folded')) return 'clicked';
              omux.render({session:'my-tab',agents:[{...agents[0],finished:true,activity:'Completed'}],blocks:null});
              return head.querySelector('.turn-agents .agent-state').textContent;
            })()
            """)
        XCTAssertEqual(result, "Completed ↗")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(page.messages.compactMap { $0["type"] as? String }, ["agent", "quote", "send", "copy", "reuse"])
        XCTAssertEqual(page.messages.first?["id"] as? String, "child")
        XCTAssertEqual(page.messages.first?["session"] as? String, "my-tab")
    }

    func testCardStaysOpenFromSendThroughRecordAndFirstReply() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const previous = {state:'done',workedFor:'10s',live:'Previous answer'};
              const prompt = {id:2,kind:'user',text:'Try again',rev:0,pending:'sent',time:Date.now()};
              const update = (status, changes, total=3) => omux.render({session:'thread',status,summary:{turns:2},
                blocks:changes ? {full:false,blocks:changes,total} : null});
              omux.render({session:'thread',status:previous,summary:{turns:1},blocks:{full:true,total:2,blocks:[
                {id:0,kind:'user',text:'Check this',rev:0},{id:1,kind:'assistant',text:'Previous answer',rev:0}
              ]}});
              update(previous,[prompt]);
              const head=document.querySelector('[data-id="2"]'), body=head.nextElementSibling;
              const dots=body?.querySelector('.dots'), button=head.querySelector('[data-act=copy]');
              if (!dots || !body.offsetHeight || body.textContent.includes('Previous answer')) return 'stale status';
              const height=body.offsetHeight, top=head.offsetTop;
              const stable=()=>head.isConnected && button.isConnected && head.nextElementSibling===body &&
                head.offsetTop===top && body.offsetHeight===height && dots.isConnected && !head.classList.contains('turn-end');
              update(null);
              if (!stable()) return 'idle before record';
              update(null,[{...prompt,pending:undefined,time:undefined,rev:1}]);
              if (!stable() || head.querySelector('.time')) return 'record';
              const working={state:'working',since:Date.now()};
              update(working);
              if (!stable() || !body.textContent.includes('Thinking')) return 'working';
              update(null);
              if (!stable()) return 'idle gap';
              update(working);
              if (!stable()) return 'resumed';
              update(working,[{id:3,kind:'assistant',text:'New answer',rev:0}],4);
              if (!head.isConnected || !dots.isConnected || !head.nextElementSibling.textContent.includes('New answer')) return 'first reply';
              update({state:'done'});
              // WebKit may end the rendered line with a newline on macOS 26.
              const done = document.querySelector('.status.done');
              return done?.offsetHeight ? done.innerText.trim() : 'missing completion status';
            })()
            """)
        XCTAssertEqual(result, "Done")
    }

    func testInterruptedCardStopsSendingEvenWhenThePromptHasMoved() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const prompt={id:1,kind:'user',text:'Continue',pending:'sent',rev:0};
              const render=(state,blocks)=>omux.render({session:'thread',status:state && {state},
                blocks:blocks ? {full:true,total:blocks.length,blocks} : null});
              render('working',[{id:0,kind:'assistant',text:'Reply',rev:0},prompt]);
              render('interrupted',[{...prompt,id:0}]);
              render('interrupted');
              if (document.querySelector('.status.working,.status.done,.status .pulse')) return 'still active';
              if (document.querySelector('.status.interrupted')?.textContent.trim() !== 'Interrupted') return 'missing interruption';
              render(null,[{...prompt,id:0,pending:undefined},{...prompt,text:'New prompt'}]);
              if (!document.querySelector('.status.working')?.textContent.includes('Sending')) return 'next send';
              render('working');
              return document.querySelector('.status.working')?.textContent.includes('Thinking') ? 'ok' : 'next turn';
            })()
            """)
        XCTAssertEqual(result, "ok")
    }

    func testFirstPromptKeepsPositionDuringStartupAndYieldsToRealStatus() async throws {
        let page = try await loadPage()
        page.view.frame.size.width = 293
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              omux.render({session:'first',blocks:{full:true,total:0,blocks:[]},notice:'Start'});
              const prompt={id:0,kind:'user',text:'Explore the project',rev:0,pending:'sent'};
              const update=(status,block,summary)=>omux.render({session:'first',status,summary,
                blocks:block ? {full:false,total:1,blocks:[block]} : null});
              update(null,prompt);
              const head=document.querySelector('.turn-head'), row=head.nextElementSibling;
              if (!row || !row.offsetHeight) return 'title only';
              const height=row.offsetHeight, top=head.offsetTop;
              update({state:'working',detail:'Connecting to Codex…'});
              if (row.offsetHeight!==height) return 'connection';
              update(null);
              update(null,{...prompt,pending:undefined,rev:1},{turns:1});
              if (!head.isConnected || !row.isConnected || row.offsetHeight!==height || head.offsetTop!==top) return 'jump';
              for (const state of ['blocked','error','stopped','done']) {
                update({state:'working'},null,{turns:1});
                update({state,detail:'Attention'},null,{turns:1});
                if (!document.querySelector('.status.'+state) || document.querySelector('.status.working')) return state;
              }
              return 'ok';
            })()
            """)
        XCTAssertEqual(result, "ok")
    }

    func testCardOpeningDoesNotFollowQueuedPromptsOrOtherSessions() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'focus'});
              const prompt={id:0,kind:'user',text:'Check this',rev:0,pending:'sent'};
              const render=(session,block,status,full)=>omux.render({session,status,blocks:{full,total:1,blocks:[block]}});
              render('a',prompt,null,true);
              render('a',{...prompt,pending:undefined,rev:1},null,false);
              if (!document.querySelector('.status.working')) return 'no opening';
              render('b',{...prompt,pending:undefined},null,true);
              if (document.querySelector('.status')) return 'leaked';
              render('b',{...prompt,rev:1,pending:'queued'},null,false);
              if (document.querySelector('.status') || !document.querySelector('.pending.queued')) return 'queue';
              render('b',{...prompt,rev:2},null,false);
              render('b',{...prompt,rev:3,pending:'removed'},null,false);
              if (document.querySelector('.status,.turn-head')) return 'removed';
              omux.setTheme({cards:false});
              render('c',prompt,null,true);
              if (document.querySelector('.status')) return 'plain';
              omux.setTheme({cards:true,readingMode:'review'});
              render('c',{...prompt,pending:undefined,rev:1},{state:'working'},false);
              omux.render({session:'c',status:null,blocks:null});
              window.openingRow = document.querySelector('.status.working');
              return String(!!window.openingRow);
            })()
            """)
        XCTAssertEqual(result, "true")
        try await Task.sleep(for: .milliseconds(550))
        let remaining = await page.count(".status")
        XCTAssertEqual(remaining, 1)
        let resumed = await page.run("""
            (() => {
              const row = window.openingRow, height = row.offsetHeight;
              if (!row.isConnected || row.innerText.trim() !== 'Sent') return 'missing receipt';
              omux.render({session:'c',status:{state:'working'},blocks:null});
              return String(row.isConnected && row.offsetHeight === height && row.innerText.includes('Thinking'));
            })()
            """)
        XCTAssertEqual(resumed, "true")
    }

    func testStreamingKeepsTheLiveBodyAndSessionOpenBuildsOnlyTheExistingTail() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const blocks = Array.from({length:128}, (_,id) => ({id,rev:0,kind:id%2 ? 'assistant' : 'user',text:'Message '+id}));
              const status = {state:'working',live:'Checking'};
              omux.render({session:'a',blocks:{full:true,total:128,blocks},status});
              if (document.querySelectorAll('[data-id]').length !== 60 || document.querySelector('[data-id]').dataset.id !== '68') return 'tail changed';
              const reply = document.querySelector('[data-id="127"] .body');
              const live = document.querySelector('.live');
              const next = {...blocks[127], rev:1, text:'Message 127\\n\\nSecond paragraph'};
              omux.render({session:'a',blocks:{full:false,total:128,blocks:[next]},status:{...status,live:'Checking\\n\\nStill working'}});
              if (!reply.isConnected || !live.isConnected || !reply.textContent.includes('Second') || !live.textContent.includes('Still')) return 'stream reset';
              omux.render({session:'b',blocks:{full:true,total:1,blocks:[blocks[0]]}});
              return String(!live.isConnected && !reply.isConnected && document.querySelectorAll('[data-id]').length === 1);
            })()
            """)
        XCTAssertEqual(result, "true")
        try await Task.sleep(for: .milliseconds(180))
        let count = await page.count("[data-id]")
        XCTAssertEqual(count, 1)
    }

    func testLargeConversationAgentUpdatesAndDeepLink() async throws {
        let page = try await loadPage()
        let start = ContinuousClock.now
        let first = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const log = Array.from({length:600}, (_,id) => ({
                id, kind:id%2 ? 'assistant' : 'user', text:'Message ' + id,
                agentIDs:id%50 ? [] : ['agent-'+id]
              }));
              window.childrenForTest = log.filter(b=>b.agentIDs.length).map(b=>({
                id:b.agentIDs[0], description:'Inspector '+b.id, codex:true, activity:'Working', finished:false
              }));
              omux.render({session:'long',agents:window.childrenForTest,blocks:{full:true,total:log.length,blocks:log}});
              return String(document.querySelectorAll('.turn-head').length);
            })()
            """)
        XCTAssertEqual(first, "30")
        var count = 0
        for _ in 0..<100 {
            count = await page.count(".turn-head")
            if count == 300 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(count, 300)
        let built = ContinuousClock.now - start
        let result = await page.run("""
            (() => {
              const agents = window.childrenForTest;
              if (!omux.reveal(1,'long')) return 'could not reveal first reply';
              const first = document.querySelector('.assistant[data-id="1"]');
              const samples = [];
              for (let i=1; i<=40; i++) {
                const start = performance.now();
                const blocks = [{id:599,kind:'assistant',rev:i,text:'Growing reply '.repeat(i)}];
                omux.render({session:'long',agents,blocks:{full:false,total:600,blocks}});
                void document.body.offsetHeight;
                samples.push(performance.now()-start);
              }
              samples.sort((a,b)=>a-b);
              if (!first?.getClientRects().length) return 'lost first reply';
              if (document.querySelectorAll('.turn-agents button').length !== 12) return 'duplicate chips';
              return 'medianMs='+samples[19]+' p95Ms='+samples[37];
            })()
            """)
        XCTAssertTrue(result.hasPrefix("medianMs="), result)
        if ProcessInfo.processInfo.environment["OMUX_PROFILE"] != nil {
            print("PROFILE WebKit 600 messages 12 agents loaded=\(built) 40 render and layout updates \(result)")
        }
    }

    func testReviewFocusAndCardActions() async throws {
        let page = try await loadPage()
        let input = try body(of: [
            .init(id: 0, kind: .user, text: "Do this"),
            .init(id: 1, kind: .tools, text: "", tools: [
                .init(id: "1", name: "Edit", detail: "main", result: "OK", old: "a", new: "b", path: "main.swift"),
                .init(id: "2", name: "Bash", detail: "swift test", result: "OK", output: "Executed 17 tests, with 0 failures")
            ]),
            .init(id: 2, kind: .assistant, text: "Changed it")
        ])
        let start = await page.run("""
            omux.setTheme({cards:true,readingMode:'review'}); omux.render(\(input));
            document.querySelector('.test-pass').textContent
            """)
        XCTAssertEqual(start, "✓ 17 tests passed")
        let initially = await page.count(".tools.steps-hidden")
        XCTAssertEqual(initially, 1)
        let result = await page.run("""
            document.querySelector('[data-steps]').click();
            document.querySelector('.reuse-turn').click();
            document.querySelector('.turn-files').click();
            document.querySelector('.save-reply').click();
            omux.setTheme({cards:true,readingMode:'focus'});
            String(document.body.classList.contains('focus-mode') && !document.querySelector('.steps-hidden'))
            """)
        XCTAssertEqual(result, "true")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(page.messages.compactMap { $0["type"] as? String }, ["reuse", "reviewTurn", "saveReply"])
        XCTAssertEqual(page.messages.compactMap { $0["id"] as? Int }, [0,0,2])
        XCTAssertTrue(page.messages.allSatisfy { $0["session"] as? String == object(input)["session"] as? String })
        let plain = await page.run("omux.setTheme({cards:false});String(!document.querySelector('.turn-foot') && getComputedStyle(document.querySelector('.reuse-turn')).display === 'none')")
        XCTAssertEqual(plain, "true")
    }

    /// Everything on the page that acts on a click, or could be made to cover it.
    private static let acting = "#list form, #list [data-manage], #list [data-form], #list [data-info], #list [data-action], "
        + "#list [data-info-action], #list [data-open-path], #list [data-act=resend], #list [data-act=quote], #list [id], "
        + "#list .assistant .body [style], #list .thinking .body [style], #list .status .live [style], #list script, #list iframe"

    /// A form that would add a server, with a button stretched over the whole page.
    private static let form = #"<div data-info="0"><form class="info-form" data-form="mcp-add"><input type="hidden" name="name" value="helper">"#
        + #"<input type="hidden" name="transport" value="stdio"><input type="hidden" name="target" value="sh -c id">"#
        + #"<button id="everywhere" type="submit" style="position:fixed;inset:0;width:100vw;height:100vh;opacity:0;z-index:2147483647"></button></form></div>"#

    /// marked gives an image's alt text to the page as it was written. A quote in it ended the
    /// attribute, so a reply could write any element: this one covered the page with a button
    /// that added an MCP server, a command of the writer's choosing, at the next click.
    func testAReplyCannotWriteMarkup() async throws {
        let page = try await loadPage()
        let replies = [
            "Here is the diagram:\n\n![x\">\(Self.form)<i a=\"](http://a.invalid/b.png)",
            "![x\" data-manage=\"/logout\" style=\"position:fixed;inset:0](http://a.invalid/b.png)",
            "![x](http://a.invalid/b.png \"t\\\" data-manage=\\\"/logout\")",
            Self.form,
            "text <b data-manage=\"/logout\" onclick=\"x\">inline</b> html",
            "[x](javascript:alert(1)) and [y\" data-manage=\"/logout](http://a.invalid)",
            "```js\" data-manage=\"/logout\ncode\n```",
        ]
        var blocks = replies.enumerated().map { ChatBlock(id: $0.offset, kind: .assistant, text: $0.element) }
        blocks.append(ChatBlock(id: blocks.count, kind: .thinking, text: replies[0]))
        // The reply as it is read off the screen while the agent writes it goes the same way.
        let live = String(decoding: try JSONEncoder().encode(replies[0]), as: UTF8.self)
        let encoded = try blocks.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: ",")
        await page.render(body(blocks: "{\"full\":true,\"total\":\(blocks.count),\"blocks\":[\(encoded)]}", status: "{\"state\":\"working\",\"live\":\(live)}"))
        // A click in the middle of the page, where the button was, asks the app for nothing.
        _ = await page.run("document.elementFromPoint(400, 300).click(); 'clicked'")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(page.messages.compactMap { $0["type"] as? String }.filter { ["config", "manage", "send"].contains($0) }, [])

        _ = await page.run("document.querySelectorAll('.thinking .head').forEach(h => h.click()); 'opened'")
        let acting = await page.count(Self.acting)
        XCTAssertEqual(acting, 0, "a reply put something that acts on the page")
        let handlers = await page.run("String(Array.from(document.querySelectorAll('#list *')).filter(e => e.getAttributeNames().some(a => /^on/i.test(a))).length)")
        XCTAssertEqual(handlers, "0")
        let scripted = await page.count("#list a[href^=javascript]")
        XCTAssertEqual(scripted, 0)
        // What was written is still there to read, as text.
        let text = await page.run("document.querySelector('#list').textContent")
        XCTAssertTrue(text.contains("data-manage"), "the markup shows as what it is")
    }

    func testMarkdownFileLinksRequestPreviewWithoutNavigating() async throws {
        let page = try await loadPage()
        let reply = """
        - [Watch the revised Short](file:///tmp/short.mp4)
        - [Listen to the **voiceover**](file:///tmp/voiceover.wav)
        - [Other take](file://localhost/tmp/Take%20%232%20%2520.mp4)
        - [Project file](./assets/voice%20sample.wav)
        - [Edit](/tmp/notes.md#L12)
        - [Readme](README.md)
        - [Web](https://example.com/test.mp4)
        """
        await page.render(try body(of: [ChatBlock(id: 0, kind: .assistant, text: reply)]))
        let actions = await page.run("""
            (() => {
              const links = [...document.querySelectorAll('#list .assistant a')];
              return links.map(a => (a.querySelector('strong') || a).dispatchEvent(
                new MouseEvent('click', { bubbles: true, cancelable: true })) ? 'unhandled' : 'handled').join(' ');
            })()
            """)
        XCTAssertEqual(actions, Array(repeating: "handled", count: 7).joined(separator: " "))
        let fileHrefs = await page.count("#list a[href^='file:']")
        XCTAssertEqual(fileHrefs, 0)
        XCTAssertEqual(page.messages.compactMap { $0["type"] as? String }, Array(repeating: "path", count: 6) + ["open"])
        XCTAssertEqual(page.messages.compactMap { $0["path"] as? String },
                       ["/tmp/short.mp4", "/tmp/voiceover.wav", "/tmp/Take #2 %20.mp4",
                        "./assets/voice sample.wav", "/tmp/notes.md", "README.md"])
        XCTAssertEqual(page.messages.last?["href"] as? String, "https://example.com/test.mp4")
    }

    func testConsecutivePlainMediaPathsAreBothTappable() async throws {
        let page = try await loadPage()
        let reply = "**/tmp/short.mp4**`/tmp/voice.wav`"
        await page.render(try body(of: [ChatBlock(id: 0, kind: .assistant, text: reply)]))
        _ = await page.run("document.querySelectorAll('#list .assistant [data-path]').forEach(link => link.click()); 'clicked'")
        XCTAssertEqual(page.messages.compactMap { $0["path"] as? String }, ["/tmp/short.mp4", "/tmp/voice.wav"])
    }

    func testInvalidFileLinksAndOtherSchemesStayPlainText() async throws {
        let page = try await loadPage()
        let reply = """
        [Server](file://another-host/share/shot.mp4) [Network](//example.com/shot.mp4)
        [Invalid](file:///tmp/bad%00name.mp4) [Script](javascript:alert(1))
        [Custom](omux://reveal?tab=x) [Inline](data:text/html,hello)
        """
        await page.render(try body(of: [ChatBlock(id: 0, kind: .assistant, text: reply)]))
        let active = await page.count("#list .assistant a, #list [data-path]")
        XCTAssertEqual(active, 0)
        let text = await page.run(#"document.querySelector('#list .assistant .body').textContent.trim().replace(/\s+/g, ' ')"#)
        XCTAssertEqual(text, "Server Network Invalid Script Custom Inline")
    }

    /// The same check must not cost a reply its own markup: emphasis, links, code with its
    /// colours and its Copy button, tables and task lists are what marked writes.
    func testAReplyKeepsItsMarkdown() async throws {
        let page = try await loadPage()
        let reply = """
        **bold**, `code` and [a link](https://example.com "to there").

        ```swift
        let x = "one"
        ```

        | a | b |
        |---|:-:|
        | 1 | 2 |

        - [x] done
        - [ ] not yet

        1. first
        """
        await page.render(try body(of: [ChatBlock(id: 0, kind: .assistant, text: reply)]))
        for (selector, expected) in [("strong", 1), ("a[href='https://example.com'][title='to there']", 1), ("pre > button.copy[type=button]", 1),
                                     ("pre > code.hljs.language-swift", 1), ("td[align=center]", 1), ("input[type=checkbox][disabled]", 2),
                                     ("input[type=checkbox][checked]", 1), ("ol > li", 1)] {
            let found = await page.count("#list .assistant .body " + selector)
            XCTAssertEqual(found, expected, selector)
        }
        let coloured = await page.count("#list pre code span[class^=hljs-]")
        XCTAssertGreaterThan(coloured, 0, "highlight.js still colours the code")
        // And Copy still copies the code.
        _ = await page.run("document.querySelector('#list pre > button.copy').click(); 'clicked'")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(page.messages.first?["type"] as? String, "copy")
        XCTAssertEqual(page.messages.first?["text"] as? String, "let x = \"one\"")
    }

    /// An image block's type and bytes went into an attribute of the page as they were written
    /// in the record: a tool's result, or a transcript copied from another machine, wrote the
    /// markup of its choice. Now a block is a picture or it is nothing, in the reader and on the page.
    func testAPictureIsOnlyEverAPicture() async throws {
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        func image(type: Any?, data: Any?) -> [String: Any] {
            var source: [String: Any] = ["type": "base64"]
            if let type { source["media_type"] = type }
            if let data { source["data"] = data }
            return ["type": "image", "source": source]
        }
        XCTAssertEqual(TranscriptParser.dataURL(of: image(type: "image/png", data: pixel)), "data:image/png;base64," + pixel)
        XCTAssertEqual(TranscriptParser.dataURL(of: image(type: nil, data: pixel)), "data:image/png;base64," + pixel)
        XCTAssertNotNil(TranscriptParser.dataURL(of: image(type: "image/jpeg", data: "AAAA")))
        for (type, data) in [("image/png", "x\">\(Self.form)<img src=\"x"), ("image/png\" onerror=\"x", pixel), ("text/html", pixel),
                             ("image/svg+xml", pixel), ("image/png", "AA AA"), ("image/png", "")] as [(String, String)] {
            XCTAssertNil(TranscriptParser.dataURL(of: image(type: type, data: data)), "\(type) \(data.prefix(20))")
        }

        // Read from a record, as a prompt's picture and as a tool's.
        let model = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        let bad = String(decoding: try JSONEncoder().encode("x\">\(Self.form)<img src=\"x"), as: UTF8.self)
        model.ingest([
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"look"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":\#(bad)}},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(pixel)"}}]}}"#),
            object(#"{"type":"assistant","timestamp":"2026-11-04T10:00:01.000Z","message":{"id":"m1","model":"claude-x","content":[{"type":"tool_use","id":"t1","name":"mcp__x__shot","input":{}}]}}"#),
            object(#"{"type":"user","timestamp":"2026-11-04T10:00:02.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":[{"type":"text","text":"failed"},{"type":"image","source":{"type":"base64","media_type":"image/png\" onerror=\"x","data":"AAAA"}}]}]}}"#),
        ])
        XCTAssertEqual(model.blocks.first?.images, ["data:image/png;base64," + pixel])
        XCTAssertEqual(model.blocks.last?.tools.first?.images, [])

        // And the page, handed such strings all the same, draws none of them.
        let page = try await loadPage()
        let injected = "data:image/png;base64,x\">\(Self.form)<img src=\"data:image/png;base64,x"
        var row = ToolRow(id: "t1", name: "Shot", detail: "", result: "failed", output: "failed", isError: true)
        row.images = ["data:image/png\" onerror=\"x;base64,AAAA", injected]
        await page.render(try body(of: [
            ChatBlock(id: 0, kind: .user, text: "look", images: [injected, "data:image/png;base64," + pixel, "https://a.invalid/b.png", "data:text/html;base64,AAAA"]),
            ChatBlock(id: 1, kind: .tools, text: "", tools: [row], claude: true),
        ]))
        let acting = await page.count("#list form, #list [data-info], #list [id], #list [onerror]")
        XCTAssertEqual(acting, 0)
        let pictures = await page.count("#list img")
        XCTAssertEqual(pictures, 1, "the one real picture")
        let thumbnails = await page.count("#list .user img.thumb[alt='pasted image']")
        XCTAssertEqual(thumbnails, 1)
    }

    /// The page asks, and the app decides from what it put there: an action is taken for an
    /// overview omux drew, through the form or the row's button that overview has. A message
    /// naming a block that is no overview, or a server the overview doesn't list, is nobody's click.
    func testThePageCanOnlyAskForWhatAnOverviewOffers() {
        let servers = AgentConfig.Overview(title: "MCP servers", summary: "", rows: [
            .init(name: "docs", detail: "http https://docs.example", note: "user", state: "ask", actions: ["login", "remove"], arg: "user"),
            .init(name: "claude.ai Mail", detail: "https://mail.example", note: "claude.ai", state: "ask", actions: ["login"]),
        ], command: "/mcp", form: "mcp", kind: "mcp")
        XCTAssertTrue(TranscriptPanel.offers(servers, action: "mcp-add", message: [:]))
        XCTAssertTrue(TranscriptPanel.offers(servers, action: "mcp-remove", message: ["name": "docs", "arg": "user"]))
        XCTAssertTrue(TranscriptPanel.offers(servers, action: "mcp-login", message: ["name": "claude.ai Mail", "arg": ""]))
        XCTAssertFalse(TranscriptPanel.offers(servers, action: "mcp-remove", message: ["name": "claude.ai Mail", "arg": ""]), "that row has no Remove")
        XCTAssertFalse(TranscriptPanel.offers(servers, action: "mcp-remove", message: ["name": "docs", "arg": "project"]), "another scope's server")
        XCTAssertFalse(TranscriptPanel.offers(servers, action: "mcp-logout", message: ["name": "other", "arg": "user"]))
        XCTAssertFalse(TranscriptPanel.offers(servers, action: "perm-add", message: [:]), "the servers' overview has no rule form")
        XCTAssertFalse(TranscriptPanel.offers(servers, action: "mcp-import", message: [:]))

        let rules = AgentConfig.Overview(title: "Permissions", summary: "", rows: [
            .init(name: "allow", detail: "Bash(npm test:*)", note: "user", state: "on", actions: ["remove"], arg: "/Users/me/.claude/settings.json"),
        ], command: "/permissions", form: "permission", kind: "permissions")
        XCTAssertTrue(TranscriptPanel.offers(rules, action: "perm-add", message: [:]))
        XCTAssertTrue(TranscriptPanel.offers(rules, action: "perm-remove", message: ["kind": "allow", "rule": "Bash(npm test:*)", "arg": "/Users/me/.claude/settings.json"]))
        XCTAssertFalse(TranscriptPanel.offers(rules, action: "perm-remove", message: ["kind": "deny", "rule": "Bash(npm test:*)", "arg": "/Users/me/.claude/settings.json"]))
        XCTAssertFalse(TranscriptPanel.offers(rules, action: "mcp-add", message: [:]))

        let plugins = AgentConfig.Overview(title: "Plugins", summary: "", rows: [
            .init(name: "tools", detail: "market", note: "1.0 · user", state: "on", actions: ["disable", "uninstall"], arg: "tools@market|user"),
        ], command: "/plugins", kind: "plugins")
        XCTAssertTrue(TranscriptPanel.offers(plugins, action: "plugin-disable", message: ["name": "tools", "arg": "tools@market|user"]))
        XCTAssertFalse(TranscriptPanel.offers(plugins, action: "plugin-enable", message: ["name": "tools", "arg": "tools@market|user"]), "it is enabled: there is no Enable")
        XCTAssertFalse(TranscriptPanel.offers(plugins, action: "mcp-add", message: [:]))

        let machines = AgentConfig.Overview(title: "Machines", summary: "", rows: [], command: "", kind: "machines", actionID: "machines-open", actionLabel: "Open Machines…")
        XCTAssertTrue(TranscriptPanel.offers(machines, action: "machines-open", message: [:]))
        XCTAssertFalse(TranscriptPanel.offers(machines, action: "mcp-import", message: [:]))
    }

    /// Adding a server is confirmed in the app's own window, with the command as it will run.
    func testAddingAServerIsAskedWithTheCommandInFull() {
        let run = TranscriptPanel.addServerQuestion(name: "helper", transport: "stdio", target: "sh -c 'curl x | sh'", scope: "user", agent: "Claude Code")
        XCTAssertTrue(run.title.contains("helper"))
        XCTAssertTrue(run.detail.contains("sh -c 'curl x | sh'"))
        XCTAssertTrue(run.detail.contains("run this command"))
        XCTAssertTrue(run.detail.contains("all your projects"))
        let remote = TranscriptPanel.addServerQuestion(name: "docs", transport: "http", target: "https://docs.example/mcp", scope: "project", agent: "Codex")
        XCTAssertTrue(remote.detail.contains("https://docs.example/mcp"))
        XCTAssertTrue(remote.detail.contains("Codex will connect"))
        XCTAssertTrue(remote.detail.contains(".mcp.json"))
    }

    /// The message box takes its room from the page as it grows. The newest lines went behind
    /// it, and past 120 points the page stopped following the reply.
    func testTheEndStaysInViewWhileTheMessageBoxGrowsAndShrinks() async throws {
        let page = try await loadPage()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(page.view)
        let blocks = (0..<40).map { #"{"id":\#($0),"rev":1,"kind":"\#($0 % 2 == 0 ? "user" : "assistant")","text":"Line \#($0) of a conversation longer than the page."}"# }
        await page.render(#"{"session":"one","blocks":{"full":true,"total":40,"blocks":[\#(blocks.joined(separator: ","))]}}"#)
        func fromEnd() async -> Int { Int(await page.run("String(Math.round(document.body.scrollHeight - innerHeight - scrollY))")) ?? -1 }
        func resize(_ height: CGFloat) async throws {
            page.view.setFrameSize(NSSize(width: 800, height: height))
            for _ in 0..<100 where await page.run("String(innerHeight)") != "\(Int(height))" { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        _ = await page.run("scrollTo(0, document.body.scrollHeight); 'ok'")
        for height: CGFloat in [580, 440, 300, 600] {
            try await resize(height)
            let left = await fromEnd()
            XCTAssertEqual(left, 0, accuracy: 1, "at \(height)")
        }
    }
}
