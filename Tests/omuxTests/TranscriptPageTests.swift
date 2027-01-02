import SwiftUI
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
        let view = TranscriptPageView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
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

    /// A window in front with the page and a text box: a page only has the keyboard in there.
    private final class FrontWindow: NSWindow {
        let page: Page, box = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        private var front = true
        override var isKeyWindow: Bool { front }
        override var canBecomeKey: Bool { true }

        init(_ page: Page) {
            self.page = page
            super.init(contentRect: page.view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            contentView?.addSubview(page.view)
            contentView?.addSubview(box)
        }

        /// Gives the keyboard to the page or to the box, and waits until the page knows.
        func give(to view: NSView) async throws {
            makeFirstResponder(view)
            let has = String(view === page.view)
            for _ in 0..<100 where await page.run("String(document.hasFocus())") != has { try await Task.sleep(for: .milliseconds(20)) }
        }

        /// Tab or Shift-Tab in the box, which brings the keyboard into the page.
        func tab(back: Bool) async throws {
            try await give(to: box)
            box.nextKeyView = page.view
            page.view.nextKeyView = box
            if back { selectKeyView(preceding: box) } else { selectKeyView(following: box) }
            try await Task.sleep(for: .milliseconds(150))
        }

        /// What a selector finds, just inside its lower edge.
        private func place(_ selector: String, _ right: Int = 20) async -> NSPoint {
            let at = await page.run("(() => { const r=document.querySelector('\(selector)').getBoundingClientRect(); return (r.left+\(right))+' '+(r.bottom-3); })()").split(separator: " ").compactMap { Double($0) }
            return page.view.convert(NSPoint(x: at[0], y: page.view.isFlipped ? at[1] : page.view.bounds.height - at[1]), to: nil)
        }

        private func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        /// Presses the mouse on what a selector finds. `script` runs on the page before it is let go.
        func click(_ selector: String, while script: String? = nil) async throws {
            let point = await place(selector)
            page.view.mouseDown(with: event(.leftMouseDown, at: point))
            if let script {
                try await Task.sleep(for: .milliseconds(60))
                _ = await page.run(script)
                try await Task.sleep(for: .milliseconds(60))
            }
            page.view.mouseUp(with: event(.leftMouseUp, at: point))
            try await Task.sleep(for: .milliseconds(150))
        }

        /// Marks the words from one place to another with the mouse. Gives back what was marked
        /// before it was let go.
        func mark(from: String, to: String) async throws -> String {
            let start = await place(from), end = await place(to, 110)
            page.view.mouseDown(with: event(.leftMouseDown, at: start))
            for step in 1...6 {
                try await Task.sleep(for: .milliseconds(40))
                let way = Double(step) / 6
                page.view.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * way, y: start.y + (end.y - start.y) * way)))
            }
            try await Task.sleep(for: .milliseconds(100))
            let marked = await page.run("getSelection().toString()")
            page.view.mouseUp(with: event(.leftMouseUp, at: end))
            try await Task.sleep(for: .milliseconds(150))
            return marked
        }

        /// Another app comes to the front, and this one again.
        func leaveAndComeBack() async throws {
            for (now, name) in [(false, NSWindow.didResignKeyNotification), (true, NSWindow.didBecomeKeyNotification)] {
                front = now
                NotificationCenter.default.post(name: name, object: self)
                for _ in 0..<100 where await page.run("String(document.hasFocus())") != String(now) { try await Task.sleep(for: .milliseconds(20)) }
            }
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
    private func body(blocks: String, status: String = "null", session: String = UUID().uuidString) -> String {
        "{\"blocks\":\(blocks),\"session\":\"\(session)\",\"name\":\"t\",\"truncated\":false,\"agents\":[],\"git\":false,\"status\":\(status)}"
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
            (output.replacingOccurrences(of: "0 failures", with: "1 failure"), "2 tests failed"),
            // Files aren't tests, and each runner has its own way to say it.
            (" Test Files  3 passed (3)\n      Tests  11 passed (11)\n   Duration  1.20s", "✓ 11 tests passed"),
            (" Test Files  1 failed | 2 passed (3)\n      Tests  2 failed | 9 passed | 1 skipped (12)", "2 tests failed"),
            ("Test Suites: 3 passed, 3 total\nTests:       1 skipped, 41 passed, 42 total\nTime: 2 s", "✓ 41 tests passed"),
            ("======== 12 passed, 2 warnings in 0.42s ========", "✓ 12 tests passed"),
            ("===== 1 failed, 12 passed in 0.42s =====", "1 test failed"),
            ("test result: ok. 12 passed; 0 failed; 1 ignored; 0 measured\n\ntest result: ok. 3 passed; 0 failed; 0 ignored", "✓ 15 tests passed"),
            ("ok | 7 passed | 0 failed (12ms)", "✓ 7 tests passed"),
            ("  1 failed\n    login.spec.ts:4:1 › signs in\n  3 passed (5.2s)", "1 test failed"),
            ("  12 passing (30ms)\n", "✓ 12 tests passed"),
            ("# tests 5\n# pass 5\n# fail 0", "✓ 5 tests passed"),
            (" 8 pass\n 0 fail\nRan 8 tests across 2 files.", "✓ 8 tests passed"),
            ("12 examples, 0 failures", "✓ 12 tests passed"),
            ("OK (6 tests, 20 assertions)", "✓ 6 tests passed"),
            ("Passed!  - Failed:     0, Passed:    12, Skipped:     0, Total:    12", "✓ 12 tests passed"),
            ("✔ Test run with 9 tests in 2 suites passed after 0.021 seconds.", "✓ 9 tests passed"),
            ("--- FAIL: TestLogin (0.00s)\nFAIL\tshop/auth\t0.2s", "Tests failed"),
            // Not a runner's words: nothing is claimed.
            ("auth.log: 2 failed logins from 10.0.0.4\n3 passed the check", ""),
            ("README: 100 tests passed last week", "")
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

    /// A line changed in a passage of twenty read as twenty added and twenty removed.
    func testLineCountsAreWhatAnEditReallyChanges() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const passage=Array.from({length:20},(_,i)=>'line '+i), changed=[...passage]; changed[9]='nine'; changed.splice(15,0,'more');
              const edit=(id,old,fresh)=>({id,name:'Edit',detail:'a',path:'/a',old,new:fresh,result:'ok',running:false});
              const rows=[edit('a',passage.join('\\n'),changed.join('\\n')), edit('b','one\\ntwo\\n','one\\ntwo'), edit('c',null,'new\\nfile\\n'), edit('d','gone\\n','')];
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              omux.render({session:'a',git:true,blocks:{full:true,total:3,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,claude:true,tools:rows},{id:2,kind:'assistant',text:'Done',rev:0}]}});
              const read=q=>[...document.querySelectorAll(q)].map(n=>n.textContent).join(' ');
              const steps=read('.tool .meta'), turn=read('.turn-files');
              document.querySelector('.tool').click();
              const shown=kind=>document.querySelectorAll('.diff > .'+kind).length;
              return [steps,turn,shown('a'),shown('d'),shown('c')].join(' | ');
            })()
            """)
        XCTAssertEqual(result, "+2−1 +0−0 +2−0 +0−1 | 1 file +4−2 | 2 | 1 | 19")
    }

    func testWhatTheUserTurnedDownIsNoFailure() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const row=(id,result,trouble)=>({id,name:'Bash',detail:'ls',result,trouble,output:'x',isError:true});
              const tools=[row('a','Declined','Use tabs'),row('b','Declined'),row('c','Failed','No such file'),row('d','Failed'),row('e','Failed'),row('f','Failed')];
              const blocks=[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',text:'',rev:0,tools},{id:2,kind:'assistant',text:'Done.',rev:0}];
              return [false,true].map(chat => {
                omux.setTheme({cards:true,chat,readingMode:'review'});
                omux.render({session:'a'+chat,agent:'claude',agentName:'Claude Code',status:null,going:false,blocks:{full:true,total:3,blocks}});
                const fold=document.querySelector('.fold')?.textContent, line=document.querySelector('.turn-foot,.turn-lead')?.textContent;
                document.querySelector('.fold')?.click();
                const said=[...document.querySelectorAll('.tool .meta')].slice(0,3).map(n=>n.className+' '+n.textContent);
                return [fold,document.querySelectorAll('.tool.failed').length,...said].join(', ');
              }).join(' | ');
            })()
            """)
        XCTAssertEqual(result, "3 earlier steps · 1 failed, 4, meta reason Declined: Use tabs, meta Declined, meta error Failed: No such file"
            + " | 3 earlier steps · 1 failed, 4, meta reason Declined: Use tabs, meta Declined, meta error No such file")
    }

    /// Gemini names the whole file. A change further down than the opened step shows wasn't in it.
    func testAnOpenedDiffShowsTheChangeHoweverFarDown() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const file=(at,word)=>Array.from({length:900},(_,i)=>i===at?word:'line '+i).join('\\n');
              const edit=(id,at)=>({id,name:'edit',detail:'a',path:'/a',old:file(at,'old'),new:file(at,'new'),result:'Done',running:false});
              omux.render({session:'a',blocks:{full:true,total:3,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,tools:[edit('near',5),edit('far',400)]},{id:2,kind:'assistant',text:'Done',rev:0}]}});
              return ['near','far'].map(id=>{
                document.querySelector('[data-row="'+id+'"]').click();
                const all=[...document.querySelector('[data-row="'+id+'"]').nextElementSibling.children], at=all.findIndex(line=>line.matches('.d'));
                return [all[0].textContent,at,all[at].textContent,all[at+1].textContent,all.at(-1).textContent].join();
              }).join(' | ');
            })()
            """)
        XCTAssertEqual(result, " line 0,5,−old,+new,741 more lines | 397 more lines,4,−old,+new,344 more lines")
    }

    /// A passage written anew was compared up to another length in the conversation than in Review.
    func testTheConversationAndReviewCountTheSame() async throws {
        let page = try await loadPage()
        for length in [380, 450] {
            let old = (0..<length).map { "line \($0)" }.joined(separator: "\n")
            let new = (0..<length).map { $0.isMultiple(of: 2) || $0 == length - 1 ? "new \($0)" : "line \($0)" }.joined(separator: "\n")
            let blocks: [ChatBlock] = [.init(id: 0, kind: .user, text: "Go"),
                                       .init(id: 1, kind: .tools, text: "", tools: [.init(id: "1", name: "Edit", detail: "", result: "OK", old: old, new: new, path: "a.swift")])]
            await page.render(try body(of: blocks))
            let file = try XCTUnwrap(TurnReview(tabID: UUID(), startingAt: 0, blocks: blocks)).files[0]
            let counts = await page.run("document.querySelector('.tool .meta').textContent")
            XCTAssertEqual(counts, "+\(file.added)−\(file.removed)", "\(length) lines")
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
        let reason = await page.run("document.querySelector('.tool.failed .meta.error')?.textContent")
        XCTAssertEqual(reason, "Failed")
        let printed = await page.count(".output")
        XCTAssertEqual(printed, 0, "what it printed waits for a click")
        let diffCounts = await page.count(".add, .del")
        XCTAssertEqual(diffCounts, 0)
    }

    func testChatNamesTheAgentAndKeepsTheWorkBehindItsTime() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const tool=(id,isError)=>({id,name:'Bash',detail:'ls',result:'ok',output:'x',isError});
              const blocks=[{id:0,kind:'user',text:'Fix it',rev:0},{id:1,kind:'thinking',text:'Hm',rev:0},
                {id:2,kind:'tools',text:'',rev:0,tools:[tool('a',false),tool('b',true)]},
                {id:3,kind:'assistant',text:'Fixed.',rev:0}];
              const draw=(list,status,going)=>omux.render({session:'a',agent:'claude',agentName:'Claude Code',status,going,blocks:{full:true,total:list.length,blocks:list}});
              const shown=q=>[...document.querySelectorAll(q)].filter(n=>n.getClientRects().length).length;
              draw(blocks,{state:'working'});
              if (document.body.classList.contains('cards') || !document.body.classList.contains('chat')) return 'layout';
              if (document.querySelector('.turn-lead').textContent !== 'Claude Code') return 'lead while working';
              if (shown('.tools') || shown('.thinking') || document.querySelector('.status .step-toggle').textContent !== '2 steps') return 'work open while working';
              draw(blocks,{state:'done',workedFor:'12s'});
              const lead=document.querySelector('.turn-lead button');
              if (lead?.textContent !== 'worked for 12s' || !lead.title.includes('2 steps, 1 failed')) return 'lead ' + lead?.outerHTML;
              if (shown('.tools') || shown('.thinking') || shown('.status')) return 'work or state still there';
              if (shown('.step-toggle') !== 1 || shown('.turn-foot')) return 'foot';
              lead.click();
              if (shown('.tools') !== 1 || document.querySelector('.turn-lead button').getAttribute('aria-expanded') !== 'true') return 'open';
              // An edit that waits for permission is no changed file yet.
              draw([blocks[0],{id:1,kind:'tools',text:'',rev:0,tools:[{id:'w',name:'Write',detail:'a',path:'/a',new:'x',running:true}]}],null,true);
              if (shown('.tools') !== 1 || shown('.turn-foot') || document.querySelector('.turn-lead button')) return 'waiting';
              // Nor is a question a step to look for: it is on the page.
              draw([blocks[0],{id:1,kind:'tools',text:'',rev:0,tools:[{id:'q',name:'AskUserQuestion',detail:'Storage',questions:[{question:'Where?',options:[]}],running:true}]}],null,true);
              if (shown('.tools') !== 1 || document.querySelector('.turn-lead button')) return 'question';
              // Codex's time is on the message itself.
              draw([{...blocks[0],worked:'9s'},...blocks.slice(1),{id:4,kind:'user',text:'Next',rev:0}],{state:'working'});
              if (document.querySelector('[data-id="0"] .turn-lead button')?.textContent !== 'worked for 9s') return 'earlier turn';
              // A step that failed with nothing said after it stays in sight.
              draw(blocks.slice(0,3),{state:'done'});
              document.querySelector('.turn-lead button').click();
              if (shown('.tools') !== 1) return 'failure hidden';
              omux.setTheme({cards:true,readingMode:'review'});
              if (document.querySelector('.turn-lead') || !document.body.classList.contains('cards')) return 'back to cards';
              omux.setTheme({cards:false});
              return String(!document.querySelector('.turn-lead,.turn-head'));
            })()
            """)
        XCTAssertEqual(result, "true")
    }

    /// A step that auto mode refused says so in the chat: while the agent works, under its answer
    /// and among many others. The rest of the work is put away as ever.
    func testWhatWasRefusedStaysInSight() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const row=(id,more)=>({id,name:'Bash',detail:'ls',title:'Step '+id,command:'ls '+id,output:'x',result:'Done',...more});
              const no={isError:true,result:'Not allowed',trouble:'Auto mode refused this (Production Deploy)',output:'Permission for this'};
              let rev=0;
              const draw=(tools,status,going,said)=>{
                const list=[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',text:'',rev:rev++,tools}];
                if (said) list.push({id:2,kind:'assistant',text:'Done.',rev:0});
                omux.render({session:'a',status,going,blocks:{full:true,total:list.length,blocks:list}});
              };
              const seen=q=>[...document.querySelectorAll(q)].filter(n=>n.getClientRects().length).map(n=>n.textContent.trim()).join('|');
              const refused='Step bAuto mode refused this (Production Deploy)';
              const many=['a','b','c','d','e','f'].map(id=>row(id,id==='b'?no:{}));
              draw(many.slice(0,3),{state:'working'},true);
              if (seen('.tool,.fold')!==refused) return 'at work: '+seen('.tool,.fold');
              draw(many,{state:'working'},true);
              if (seen('.tool,.fold')!==refused) return 'among many: '+seen('.tool,.fold');
              draw(many,{state:'done',workedFor:'9s'},false,true);
              if (seen('.tool,.fold')!==refused) return 'answered: '+seen('.tool,.fold');
              document.querySelector('.tool.refused').click();
              if (seen('.output').startsWith('ls b')!==true || seen('.tool,.fold')!==refused) return 'opened: '+seen('.output');
              document.querySelector('.tool.refused').click();
              document.querySelector('.turn-lead button').click();
              if (seen('.tool,.fold')!==`2 earlier steps|${refused}|Step d|Step e|Step f`) return 'all: '+seen('.tool,.fold');
              // Nothing is left to share the line for earlier ones.
              draw(['a','b','c','d','e'].map(id=>row(id,id<'c'?no:{})),{state:'done'},false,true);
              return String(!document.querySelector('.fold') && document.querySelectorAll('.tool').length);
            })()
            """)
        XCTAssertEqual(result, "5")
    }

    func testChatStepsReadAsWordsAndKeepTheirHeight() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              let rev=0;
              const user={id:0,kind:'user',text:'Go',rev:0};
              const draw=rows=>omux.render({session:'a',status:{state:'working'},going:true,blocks:{full:true,total:2,blocks:[user,{id:1,kind:'tools',text:'',rev:rev++,tools:rows}]}});
              const row=(id,more)=>({id,name:'Bash',detail:'cd /a && x',result:'Done',running:false,...more});
              const words=()=>[...document.querySelectorAll('.tool .detail')].map(n=>n.textContent.trim()).join('|');
              draw([row('a',{title:'Check the server',command:'curl -s localhost'}), row('b'), row('c',{name:'Read',detail:'a.png',path:'/x/a.png'}),
                    row('d',{name:'mcp__plugin_x_wiro__run_model',detail:'cat'})]);
              if (document.querySelector('.status .detail').textContent!=='Run model cat') return 'no word of the step';
              document.querySelector('.status .step-toggle').click();
              if (words()!=='Check the server|cd /a && x|Read a.png|Run model catwiro') return words();
              if (document.querySelector('.tool .tag, .tool .meta')) return 'tags or Done';
              const height=()=>document.querySelector('.tools').offsetHeight, four=height();
              const many=[...Array(9)].map((_,i)=>row('r'+i,{title:'Step '+i,isError:i===1,trouble:i===1?'error: no':undefined,result:i===1?'Exit 1':'Done'}));
              for (let n=5;n<=9;n++) { draw(many.slice(0,n)); if (height()!==four) return n+' steps: '+height()+' not '+four; }
              if (document.querySelector('.fold').textContent!=='6 earlier steps · 1 failed') return document.querySelector('.fold').textContent;
              document.querySelector('.fold').click();
              if (document.querySelectorAll('.tool').length!==9) return 'fold';
              // The failure is one line, with the reason; the command and the output come with a click.
              const failed=document.querySelector('.tool.failed');
              if (failed.offsetHeight!==28 || failed.querySelector('.meta').textContent!=='error: no' || document.querySelector('.output')) return 'failure';
              draw([row('a',{title:'Check the server',command:'curl -s localhost',running:true,result:undefined})]);
              draw([row('a',{title:'Check the server',command:'curl -s localhost',output:'up',result:'up'})]);
              if (getComputedStyle(document.querySelector('.tool')).animationName!=='none') return 'flash';
              document.querySelector('.tool').click();
              const open=[document.querySelector('.ran code')?.textContent, document.querySelector('.printed')?.textContent].join('|');
              document.querySelector('.tool').click();
              return document.querySelector('.output') ? 'still open' : open;
            })()
            """)
        XCTAssertEqual(result, "curl -s localhost|up")
    }

    func testPicturesOfStepsShowSmallAndOpenLarge() async throws {
        let page = try await loadPage()
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let first = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const src='data:image/png;base64,\(pixel)';
              const row=(id,name)=>({id,name,detail:id+'.png',path:'/x/'+id+'.png',result:'1 image',running:false,images:[src]});
              window.show=(rows,done)=>omux.render({session:'a',agentName:'Claude Code',status:{state:done?'done':'working'},going:!done,blocks:{full:true,total:done?3:2,blocks:[
                {id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',text:'',rev:0,tools:rows},...(done?[{id:2,kind:'assistant',text:'Done.',rev:0}]:[])]}});
              const rows=[row('a','Read'),row('b','mcp__cam__shoot')];
              show(rows,false);
              const shots=[...document.querySelectorAll('.shots .shot')];
              if (shots.map(s=>s.title).join()!=='a.png,b.png' || document.querySelector('.tool.expandable')) return 'strip';
              shots[1].click();
              const viewer=document.querySelector('.viewer');
              if (viewer.hidden || viewer.querySelector('img').src!==src) return 'closed';
              document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}));
              if (!viewer.hidden) return 'open';
              show(rows,true);
              const seen=n=>n.getClientRects().length>0;
              return [...document.querySelectorAll('.tool')].some(seen) ? 'steps' : [...document.querySelectorAll('.shot')].filter(seen).map(s=>s.title).join();
            })()
            """)
        XCTAssertEqual(first, "b.png", "the picture a tool made stays, the one that was read goes with the steps")
        XCTAssertTrue(page.messages.isEmpty, "Escape closed the picture and didn't stop the agent")
        for _ in 0..<40 where await page.count(".shot img[src^='data:image/jpeg']") < 2 { try await Task.sleep(for: .milliseconds(50)) }
        let small = await page.count(".shot img[src^='data:image/jpeg']")
        XCTAssertEqual(small, 2, "drawn from small copies")
    }

    /// Escape leaves what is open on the page, one thing at a time, and only then stops the agent.
    func testEscapeLeavesTheFormAndTheSearchBeforeItStopsTheAgent() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const info={title:'MCP servers',summary:'',form:'mcp',kind:'mcp',command:'/mcp',rows:[]};
              omux.render({session:'a',blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Servers',rev:0},{id:1,kind:'info',rev:0,info}]}});
              const escape=(node,repeat=false)=>node.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true,repeat}));
              const bar=document.querySelector('.find'), open=()=>bar.classList.contains('show');
              omux.find();
              document.querySelector('[data-add]').click();
              // A correction macOS offers takes the first Escape, and changes a name or a command.
              if ([...document.querySelectorAll('input')].some(field=>field.spellcheck)) return 'spelling';
              escape(document.querySelector('.info-form input'));
              if (document.querySelector('.info-form') || !open()) return 'form';
              if (escape(bar.querySelector('input')) || open()) return 'search';
              escape(document.body, true);
              escape(document.body);
              return 'ok';
            })()
            """)
        XCTAssertEqual(result, "ok")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(page.messages.compactMap { $0["type"] as? String }, ["compose", "interrupt"], "the box has the keyboard after a search; a held key stops nothing")
    }

    /// ⌘F in the message box: the search opens on the page that shows the session, and nowhere else.
    func testTheSearchOpensOnThePageThatShowsTheSession() async throws {
        let page = try await loadPage()
        let pages = TranscriptPages(), session = UUID()
        let shown = TranscriptPages.Page(webView: page.view)
        shown.session = session
        pages.keep(shown, for: "single")
        shown.loaded = true
        XCTAssertFalse(pages.find(in: session), "a page that is kept but not on the screen")
        let window = NSWindow(contentRect: page.view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        defer { window.close() }
        XCTAssertFalse(pages.find(in: UUID()))
        XCTAssertTrue(pages.find(in: session))
        XCTAssertTrue(window.firstResponder === page.view)
        let typing = await page.run("String(document.activeElement === document.querySelector('.find.show input'))")
        XCTAssertEqual(typing, "true")
    }

    /// Nothing in a chat opens that closes again: not a step, not the reply being written, and
    /// not the turns above when a message is sent.
    func testChatStaysStillWhileTheAgentWorks() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review',width:'narrow'});
              const text=(id,t)=>({id,kind:'assistant',text:t,rev:0});
              const tools=(id,name,more)=>({id,kind:'tools',text:'',rev:more?0:1,tools:[{id:name,name:'Bash',detail:name,result:'ok',...more}]});
              const run={running:true,result:undefined}, words='Now the second part of it, which takes the whole line and then some more. '.repeat(4);
              const blocks=[];
              for (let i=0;i<3;i++) blocks.push({id:i*2,kind:'user',text:'Question '+i,rev:0},text(i*2+1,'Answer '+i));
              const draw=(status,going,...add)=>{ for (const b of add) blocks[b.id]=b; omux.render({session:'a',agentName:'Claude Code',status,going,
                blocks:{full:!add.length,total:blocks.length,blocks:add.length?add:blocks}}); document.getAnimations().forEach(a=>{ try { a.finish(); } catch {} }); };
              const seen=()=>[...document.querySelectorAll('#list > [data-id]')].filter(n=>n.getClientRects().length).map(n=>n.dataset.id).join();
              const top=n=>Math.round(n.getBoundingClientRect().top+scrollY), line=()=>top(document.querySelector('.status .title'));
              const toggle=()=>document.querySelector('.status .step-toggle');
              draw(null,false);
              if (seen()!=='2,3,4,5') return 'opened with ' + seen();
              draw({state:'working'},true,{id:6,kind:'user',text:'Go',rev:0});
              if (seen()!=='2,3,4,5,6') return 'sent ' + seen();
              // The reply being written and the finished one have the same place and the same lines.
              draw({state:'working',live:words},true,{...blocks[6],rev:1});
              const place=top(document.querySelector('.live p')), below=line();
              draw({state:'working'},true,text(7,words));
              if (top(document.querySelector('[data-id="7"] p'))!==place || line()!==below) return 'the reply moved';
              const height=document.body.scrollHeight;
              const still=what=>document.body.scrollHeight!==height || line()!==below || seen()!=='2,3,4,5,6,7' ? what+' '+seen()+' '+(document.body.scrollHeight-height) : '';
              const bad=[[tools(8,'a',run)],[tools(8,'a')],[{id:9,kind:'thinking',text:'Hm',rev:0},tools(10,'b',run)],[tools(10,'b',{isError:true,result:'Exit 1'})]]
                .map((add,i)=>{ draw({state:'working',detail:'Step '+i},true,...add); return still('step '+i); }).find(Boolean);
              if (bad) return bad;
              if (toggle().textContent!=='2 steps' || !toggle().title.includes('1 failed')) return 'count ' + toggle().outerHTML;
              // Claude Code asks for permission: its card is the app's. A change to a file shows here.
              draw(null,true,{id:11,kind:'tools',text:'',rev:0,tools:[{id:'c',name:'Bash',detail:'c',...run}]});
              if (seen()!=='2,3,4,5,6,7') return 'asking ' + seen();
              // What it did until then opens from the line above the answer, which stays as high as it was.
              const above=()=>document.querySelector('[data-id="6"] .turn-lead button'), high=()=>document.querySelector('[data-id="6"] .turn-lead').offsetHeight, was=high();
              if (above()?.textContent!=='3 steps') return 'no way to the steps ' + above()?.textContent;
              above().click();
              if (seen()!=='2,3,4,5,6,7,8,9,10,11' || above().getAttribute('aria-expanded')!=='true') return 'opened while asking ' + seen();
              above().click();
              if (seen()!=='2,3,4,5,6,7' || high()!==was) return 'closed while asking ' + seen();
              draw({state:'working'},true);
              if (above() || high()!==was || toggle().textContent!=='3 steps') return 'two ways to the steps';
              draw(null,true);
              draw(null,true,{id:11,kind:'tools',text:'',rev:1,tools:[{id:'c',name:'Write',detail:'c',path:'/c',new:'x',...run}]});
              if (seen()!=='2,3,4,5,6,7,11') return 'change ' + seen();
              // Opened by a click, the steps stay open, also when the turn is over.
              draw({state:'working'},true,{id:11,kind:'tools',text:'',rev:2,tools:[{id:'c',name:'Write',detail:'c',path:'/c',new:'x',result:'ok'}]});
              toggle().click();
              if (seen()!=='2,3,4,5,6,7,8,9,10,11' || toggle().getAttribute('aria-expanded')!=='true') return 'open ' + seen();
              draw({state:'done',workedFor:'9s'},false,text(12,'Second.'));
              const lead=document.querySelector('[data-id="6"] .turn-lead button');
              if (seen()!=='2,3,4,5,6,7,8,9,10,11,12' || lead?.textContent!=='worked for 9s') return 'done ' + seen();
              lead.click();
              if (seen()!=='2,3,4,5,6,7,12') return 'closed ' + seen();
              // A background task reports back and the turn goes on.
              draw({state:'working'},true,{id:13,kind:'note',text:'Build finished',rev:0},tools(14,'d',run));
              if (seen()!=='2,3,4,5,6,7,12,13') return 'again ' + seen();
              draw({state:'done'},false,tools(14,'d'),text(15,'Third.'));
              if (seen()!=='2,3,4,5,6,7,12,13,15') return 'end ' + seen();
              // Left at its end and opened again, it is as short as any other.
              window.scrollTo(0,document.body.scrollHeight);
              omux.render({session:'b',blocks:{full:true,total:1,blocks:[{id:0,kind:'user',text:'New',rev:0}]}});
              if (seen()!=='0') return 'other ' + seen();
              draw({state:'done'},false);
              return seen();
            })()
            """)
        XCTAssertEqual(result, "4,5,6,7,12,13,15")
    }

    func testCardsKeepThePlaceOfWhoeverReadsWhenTheWorkFolds() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const long=n=>Array.from({length:n},(_,i)=>'Paragraph '+i+' of it.').join('\\n\\n');
              const row=i=>({id:'t'+i,name:'Bash',detail:'command '+i,result:'ok'});
              const blocks=[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',text:'',rev:0,tools:Array.from({length:30},(_,i)=>row(i))},
                {id:2,kind:'assistant',text:long(60),rev:0},{id:3,kind:'tools',text:'',rev:0,tools:[row(40)]}];
              omux.render({session:'a',status:{state:'working'},going:true,blocks:{full:true,total:4,blocks}});
              window.scrollTo(0,900); window.dispatchEvent(new WheelEvent('wheel',{deltaY:-10}));
              const top=()=>document.querySelector('[data-id="2"]').getBoundingClientRect().top;
              const height=document.body.scrollHeight, was=top();
              omux.render({session:'a',status:{state:'done'},going:false,blocks:{total:5,blocks:[{id:4,kind:'assistant',text:'Done.',rev:0}]}});
              if (document.body.scrollHeight > height - 60) return 'nothing folded ' + (height - document.body.scrollHeight);
              return Math.abs(top()-was) < 2 ? 'still' : 'moved ' + (top()-was);
            })()
            """)
        XCTAssertEqual(result, "still")
    }

    /// The tools Claude Code runs stand on its screen like a reply, in words that change by the
    /// second. The lines are as Claude Code 2.1.358 draws them.
    func testToolsOnTheScreenArentTheReply() {
        let rule = String(repeating: "─", count: 80)
        let box = ["", "✳ Architecting… (40s · ↓ 4.3k tokens)", "", rule, "❯ a draft", rule, "  ~/app  main  Opus 5.6  ctx 70%", "  ⏵⏵ auto mode on"]
        let asked = ["⏺ The answer before.", "", "❯ Look at the docs", ""]
        for tool in [["⏺ Running 1 shell command…"], ["⏺ Listing 1 directory…", "  ⎿  $ ls docs"],
                     ["⏺ Reading 1 file, running 3 shell commands · waiting for auto mode check…", "  ⎿  $ sleep 2"],
                     ["⏺ Running sleep 6; cd /private/tmp… · 5s", "  ⎿  $ sleep 6; cd /private/tmp", "     python3 - <<'E'… (3s)", "     (ctrl+b to run in background)"],
                     ["⏺ Searching for the reply hook", "  ⎿  $ grep -rn hook Sources"], ["⏺ Bash(npm test)", "  ⎿  Running…"],
                     ["  Ran 3 shell commands"], ["⏺ Background command \"Build and install\" completed (exit code 0)"]] {
            XCTAssertNil(ClaudeScreen.reply(asked + tool + box), tool[0])
            XCTAssertEqual(ClaudeScreen.reply(asked + ["⏺ I will look.", ""] + tool + box), "I will look.", tool[0])
        }
        XCTAssertEqual(ClaudeScreen.reply(asked + ["⏺ Two things…", "  the first", "", "  - and the second"] + box), "Two things…\nthe first\n\n- and the second")
        XCTAssertEqual(ClaudeScreen.reply(asked + ["● Older mark"] + box), "Older mark")
        XCTAssertNil(ClaudeScreen.reply(asked + ["⏺ Checked the docs and found the", "  cause. ·\u{a0}summary"] + box))
        XCTAssertNil(ClaudeScreen.reply(asked + box))
        XCTAssertNil(ClaudeScreen.reply([]))
        // Tries again, it says so on its screen only.
        XCTAssertEqual(ClaudeScreen.retry(asked + ["✻ API error · retrying in 18s · attempt 6/10"] + box), "API error · retrying in 18s · attempt 6/10")
        XCTAssertEqual(ClaudeScreen.retry(asked + ["✢ API error · retrying… · attempt 2/10"] + box), "API error · retrying… · attempt 2/10")
        XCTAssertNil(ClaudeScreen.retry(asked + ["⏺ It says: API error · retrying in 1s · attempt 1/10"] + box))
    }

    func testInAChatACommandsOutputOpensWithAClickOnly() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const draw=(chat,run)=>{ omux.setTheme({cards:true,chat,readingMode:'review'});
                omux.render({session:chat?'a':'b',status:{state:'working'},going:true,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Go',rev:0},
                  {id:1,kind:'tools',text:'',rev:run?0:1,tools:[{id:'t',name:'Bash',detail:'npm test',output:'one\\ntwo',...(run?{running:true}:{result:'ok'})}]}]}}); };
              const open=()=>!!document.querySelector('[data-id="1"] .chev[data-open="true"]');
              draw(false,true); const cards=open();
              draw(true,true); document.querySelector('.status .step-toggle').click();
              const during=open(); draw(true,false);
              return [cards,during,open()].join();
            })()
            """)
        XCTAssertEqual(result, "true,false,false")
    }

    /// The way down promised "3 new" for steps that show nothing, and "20 new" in a conversation
    /// one only came back to.
    func testTheWayDownCountsOnlyWhatIsThereToSee() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        _ = await page.run("draw('a',8,{status:{state:'working'},going:true}); 'ok'")
        try await Task.sleep(for: .milliseconds(750))
        let result = await page.run("""
            (() => {
              const busy={status:{state:'working'},going:true}, seen=[], text=()=>seen.push(document.querySelector('.jump').textContent.slice(2));
              const steps=id=>({id,kind:'tools',rev:0,tools:[{id:'t'+id,name:'Bash',detail:'ls',running:false,result:'ok'}]});
              window.dispatchEvent(new WheelEvent('wheel',{deltaY:-10})); scrollTo(0,200);
              more('a',[steps(8),{id:9,kind:'thinking',text:'So',rev:0},steps(10)],busy); text();
              more('a',[{id:11,kind:'assistant',text:'A reply',rev:0}],busy); text();
              // Opened, the steps are there to see.
              [...document.querySelectorAll('.step-toggle')].at(-1).click();
              more('a',[steps(12)],busy); text();
              draw('b',4); draw('a',8,busy); text();
              return seen.join(', ');
            })()
            """)
        XCTAssertEqual(result, "Latest, 1 new, 2 new, Latest")
    }

    /// A question three days old said "02:05 PM", as if it had just been asked.
    func testATimeFromAnotherDaySaysTheDay() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true}", "{cards:true}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme({...\(look),readingMode:'review'});
                  const now=Date.now(), then=now-3*864e5, hour=ms=>new Date(ms).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'});
                  const day=ms=>new Date(ms).toLocaleDateString([],{month:'short',day:'numeric'});
                  omux.render({session:JSON.stringify(\(look)),summary:{turns:2,started:then},status:null,going:false,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Then',time:then,rev:0},{id:1,kind:'user',text:'Now',time:now,rev:0}]}});
                  const [first,last]=[...document.querySelectorAll('.user .time')], start=document.querySelector('.summary').textContent;
                  // The day makes it longer: it still ends before the button beside it.
                  const words=document.createRange(); words.selectNodeContents(first);
                  const clear=!first.getClientRects().length || words.getBoundingClientRect().right<=first.parentElement.querySelector('.reuse-turn').getBoundingClientRect().left || first.parentElement.matches('.user:not(.turn-head) *');
                  return [first.textContent.startsWith(day(then)) && first.textContent.endsWith(hour(then)), last.textContent===hour(now), start.startsWith('Started '+first.textContent), clear].join();
                })()
                """)
            XCTAssertEqual(result, "true,true,true,true", look)
        }
    }

    /// The bar of a quote hung over its last line, the Copy button slid away with the code, and a
    /// long word in an error ran off the page.
    func testQuotesCodeAndErrorsKeepTheirShape() async throws {
        let page = try await loadPage()
        page.view.frame.size.width = 420
        for look in ["{cards:true,chat:true}", "{cards:true,chat:true,density:'compact'}", "{cards:true}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme({...\(look),readingMode:'review'});
                  const text='> One\\n>\\n> Two\\n\\n```\\n'+'let it = run() '.repeat(30)+'\\n```\\n\\nEnd';
                  omux.render({session:JSON.stringify(\(look)),status:{state:'error',detail:'ENOENT /'+'a_long_name/'.repeat(12)},going:false,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'assistant',text,rev:0}]}});
                  const box=q=>document.querySelector(q).getBoundingClientRect(), below=box('blockquote').bottom-box('blockquote p:last-child').bottom;
                  const code=document.querySelector('pre code'), button=box('pre .copy').right;
                  code.scrollLeft=300;
                  const status=document.querySelector('.status.error'), dot=status.firstElementChild.getBoundingClientRect(), line=status.lastElementChild;
                  const middle=(dot.top+dot.bottom)/2-line.getBoundingClientRect().top;
                  return [Math.round(below)===2,code.scrollLeft===300 && box('pre .copy').right===button,line.getBoundingClientRect().right<=innerWidth && line.scrollWidth<=line.clientWidth+1,line.offsetHeight>30,Math.abs(middle-9.3)<2].join();
                })()
                """)
            XCTAssertEqual(result, "true,true,true,true,true", look)
        }
    }

    /// Steps, thoughts and file names took the mouse only. What has the keyboard keeps it while the
    /// agent works, and never takes it from the message box.
    func testTheKeyboardReachesStepsThoughtsAndFiles() async throws {
        let page = try await loadPage(), window = FrontWindow(page)
        defer { window.close() }
        for look in ["{cards:true,chat:true}", "{cards:true}", "{cards:false}"] {
            try await window.give(to: page.view)
            page.messages = []
            let result = await page.run("""
                (() => {
                  omux.setTheme({...\(look),readingMode:'review'});
                  window.tools=n=>({id:1,kind:'tools',rev:n,tools:Array.from({length:n},(_,i)=>({id:'t'+i,name:'Bash',detail:'npm '+i,output:'out '+i,result:'ok',running:false}))});
                  window.update=n=>omux.render({session:JSON.stringify(\(look)),status:null,going:false,blocks:{full:false,total:4,blocks:[tools(n)]}});
                  omux.render({session:JSON.stringify(\(look)),status:null,going:false,blocks:{full:true,total:4,blocks:[{id:0,kind:'user',text:'Go',rev:0},tools(6),{id:2,kind:'thinking',text:'Hm',rev:0},{id:3,kind:'assistant',text:'See src/a.ts:3',rev:0}]}});
                  document.querySelector('.step-toggle')?.click();
                  const seen=[], to=q=>document.querySelector(q).focus(), press=(key,more)=>document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true,...more}));
                  const told=()=>{ const at=document.activeElement; seen.push((at.dataset.key||at.tagName)+' '+at.getAttribute('aria-expanded')); };
                  to('.fold'); press('Enter'); told();
                  to('[data-key="t5"]'); press(' '); told();
                  // The key is still down, and the agent goes on.
                  press(' ',{repeat:true}); update(7); told();
                  seen.push(document.querySelectorAll('.tool').length, document.querySelector('.output').textContent);
                  // A button keeps what is typed at it; a file's name is no button.
                  press('x');
                  to('[data-key="thought"]'); press('Enter'); told();
                  to('.path'); press('Enter'); press('y');
                  // The mouse leaves nothing behind: Space scrolls the page after it.
                  to('[data-key="t5"]'); document.activeElement.dispatchEvent(new MouseEvent('click',{bubbles:true,detail:1})); told();
                  to('[data-key="t4"]');
                  return seen.join(', ');
                })()
                """)
            XCTAssertEqual(result, "fold true, t5 true, t5 true, 7, out 5, thought true, BODY null", look)
            XCTAssertEqual(page.messages.map { ($0["text"] ?? $0["path"]) as? String }, ["src/a.ts", "y"], look)
            try await window.give(to: window.box)
            _ = await page.run("update(8); 'ok'")
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(window.firstResponder === window.box, look)
        }
    }

    /// Tab enters a page at its first button, which is where the conversation starts, and Shift-Tab
    /// at its last one.
    func testTabComesInAtWhatIsOnTheScreen() async throws {
        let page = try await loadPage(), window = FrontWindow(page)
        defer { window.close() }
        _ = await page.run("""
            (() => {
              const text='See src/a.ts:3 for the line that is there to be read. '.repeat(60);
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              omux.render({session:'a',status:null,going:false,blocks:{full:true,total:4,blocks:[0,1,2,3].map(id=>({id,kind:id%2?'assistant':'user',text:id%2?text:'Go',rev:0}))}});
              window.entered=()=>{ const at=document.activeElement, box=at.getBoundingClientRect(); return [scrollY===before, at.matches('.path'), box.top>=0 && box.top<innerHeight].join(); };
            })()
            """)
        try await Task.sleep(for: .milliseconds(200))
        for place in ["1200", "99999"] {
            for (back, had) in [(false, "BODY"), (true, "BODY"), (false, "SPAN")] {
                try await window.give(to: page.view)
                // The page's first button may have had the keyboard before.
                let start = await page.run("document.activeElement.blur(); scrollTo(0,0); if ('\(had)'==='SPAN') document.querySelector('.path').focus(); scrollTo(0,\(place)); window.before=scrollY; document.activeElement.tagName+(before>600)")
                try await window.tab(back: back)
                let entered = await page.run("entered()")
                XCTAssertEqual([start, entered], [had + "true", "true,true,true"], "\(place) \(back)")
            }
        }
    }

    /// The other side of it: what has the keyboard keeps it, also when it was scrolled out of sight.
    func testTheKeyboardStaysWhereItIsOutOfSight() async throws {
        let page = try await loadPage(), window = FrontWindow(page)
        defer { window.close() }
        try await window.give(to: page.view)
        _ = await page.run("""
            (() => {
              const info={title:'MCP servers',summary:'',form:'mcp',kind:'mcp',command:'/mcp',rows:[]}, text='See src/a.ts:3 for the line that is there to be read. '.repeat(60);
              window.at=()=>{ const at=document.activeElement; return (at.dataset.key||at.placeholder||at.tagName)+' '+(at.getBoundingClientRect().bottom<0)+' '+scrollY; };
              window.steps=n=>({id:1,kind:'tools',rev:n,tools:Array.from({length:n},(_,i)=>({id:'t'+i,name:'Bash',detail:'npm '+i,output:'out',result:'ok',running:false}))});
              omux.setTheme({cards:false});
              omux.render({session:'a',status:null,going:false,blocks:{full:true,total:6,blocks:[{id:0,kind:'info',rev:0,info},steps(2),...[2,3,4,5].map(id=>({id,kind:'assistant',text,rev:0}))]}});
              document.querySelector('[data-add]').click();
            })()
            """)
        // The page is at its end by then.
        try await Task.sleep(for: .milliseconds(200))
        let ready = await page.run("scrollTo(0,900); document.querySelector('.info-form input').focus({preventScroll:true}); at()")
        XCTAssertTrue(ready.hasSuffix("true 900"), "a field: " + ready)
        try await window.leaveAndComeBack()
        let back = await page.run("at()")
        XCTAssertEqual(back, ready, "the field, back from another app")
        // A step is in sight when Tab reaches it, and scrolled away then.
        let step = await page.run("scrollTo(0,0); document.querySelector('[data-key=t1]').focus(); scrollTo(0,900); at()")
        try await window.leaveAndComeBack()
        let same = await page.run("at()")
        XCTAssertEqual([step, same], ["t1 true 900", "t1 true 900"], "a step, back from another app")
        let drawn = await page.run("omux.render({session:'a',status:null,going:false,blocks:{full:false,total:6,blocks:[steps(3)]}}); at()")
        XCTAssertTrue(drawn.hasPrefix("t1 true"), "the step drawn anew: " + drawn)
        // Cut off by the window's edge, what is clicked gets the click.
        func cut(_ what: String) async throws -> [String] {
            let before = await page.run("document.activeElement.blur(); scrollTo(0,0); scrollTo(0,document.querySelector('\(what)').getBoundingClientRect().bottom-8); String(scrollY)")
            try await window.click(what)
            return [before, await page.run("at()")]
        }
        let field = try await cut(".info-form input")
        XCTAssertEqual(field[1], "name false " + field[0], "the field clicked at its edge")
        let clicked = try await cut("[data-key=t1]")[1], outputs = await page.count(".output")
        XCTAssertTrue(clicked.hasPrefix("BODY") && outputs == 1, "the step clicked at its edge: " + clicked)
    }

    /// The mouse gives the keyboard to the step or the file name it is pressed on, and the page took
    /// it away again. The words marked from there on were unmarked with it, before one could copy them.
    func testWordsMarkedFromAStepOrAFileNameStayMarked() async throws {
        let page = try await loadPage(), window = FrontWindow(page)
        defer { window.close() }
        try await window.give(to: page.view)
        for look in ["{cards:true,chat:true}", "{cards:true}", "{cards:false}"] {
            _ = await page.run("""
                omux.setTheme({...\(look),readingMode:'review'});
                window.tools=n=>({id:1,kind:'tools',rev:n,tools:[{id:'t0',name:'Bash',detail:'npm run build',output:'out '+n,result:'ok',running:false}]});
                window.draw=(full,blocks)=>omux.render({session:JSON.stringify(\(look)),status:null,going:false,blocks:{full,total:4,blocks}});
                draw(true,[{id:0,kind:'user',text:'Go',rev:0},tools(0),{id:2,kind:'assistant',text:'See src/a.ts:3 for the line.',rev:0},{id:3,kind:'assistant',text:'This is the rest of the answer.',rev:0}]);
                document.querySelector('.step-toggle')?.click(); 'ok'
                """)
            try await Task.sleep(for: .milliseconds(300))
            let answer = "[data-id=\"3\"] .body p"
            // The last one is let go below the conversation.
            for (from, to) in [(".path", answer), ("[data-key=t0]", answer), ("[data-key=t0]", "body")] {
                _ = await page.run("getSelection().removeAllRanges(); 'ok'")
                let marked = try await window.mark(from: from, to: to)
                XCTAssertTrue(marked.contains("for the line"), "\(look) \(from) \(to): \(marked)")
                let left = await page.run("getSelection()+'|'+document.activeElement.tagName")
                XCTAssertEqual(left, marked + "|BODY", "\(look) \(from) \(to)")
            }
            // The step is drawn anew while the button is down.
            try await window.click("[data-key=t0]", while: "draw(false,[tools(1)]); 'ok'")
            let at = await page.run("document.activeElement.tagName")
            XCTAssertEqual(at, "BODY", look)
        }
    }

    /// The button that opened the steps was written anew with them, and the keyboard was nowhere.
    /// Remove, pressed far down a long list, sent the list back to its top, away from its question.
    func testTheKeyboardAndTheListStayWhereAButtonWasPressed() async throws {
        let page = try await loadPage(), window = FrontWindow(page)
        defer { window.close() }
        try await window.give(to: page.view)
        for (look, before) in [("{cards:true,chat:true}", "steps true, steps false, ag, "), ("{cards:true}", "steps true, steps false, ag, "), ("{cards:false}", "")] {
            let result = await page.run("""
                (() => {
                  omux.setTheme({...\(look),readingMode:'review'});
                  const rows=Array.from({length:60},(_,i)=>({name:'allow',detail:'Bash(npm '+i+')',state:'',actions:['remove']}));
                  const draw=(n,blocks)=>omux.render({session:JSON.stringify(\(look)),status:null,going:false,blocks:{full:n===1,total:4,blocks},
                    agents:[{id:'ag',description:'Look',activity:'Reading '+n,elapsed:n+'s',finished:false,blocked:false,fresh:true}]});
                  draw(1,[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,tools:[{id:'t0',name:'Bash',detail:'ls',result:'ok',running:false}]},{id:2,kind:'assistant',text:'So',rev:0},
                    {id:3,kind:'info',rev:0,info:{title:'Permissions',kind:'permissions',command:'/permissions',rows}}]);
                  const seen=[], tell=()=>{ const at=document.activeElement, {steps,agent,action,confirm}=at.dataset; seen.push(steps!=null ? 'steps '+at.getAttribute('aria-expanded') : agent||action||confirm||at.tagName); };
                  const press=button=>{ button.focus({preventScroll:true}); button.click(); tell(); };
                  if (document.querySelector('.step-toggle')) {
                    press(document.querySelector('.step-toggle')); press(document.querySelector('.step-toggle'));
                    document.querySelector('.turn-agents button').focus(); draw(2,[]); tell();
                  }
                  const list=()=>document.querySelector('.info-rows'), row=()=>document.querySelectorAll('.info-row')[40], top=node=>node.getBoundingClientRect().top;
                  list().scrollTop=top(row())-top(list())-100;
                  const was=list().scrollTop, stays=()=>seen.push(was>0 && list().scrollTop===was);
                  press(row().querySelector('button')); stays();
                  press(document.querySelector('[data-confirm=no]')); stays();
                  return seen.join(', ');
                })()
                """)
            XCTAssertEqual(result, before + "no, true, remove, true", look)
        }
    }

    /// Until the page is loaded a stand-in shows the end of the conversation. In a chat it drew the
    /// steps too, which went away again when the page took over.
    func testTheStandInLeavesOutTheStepsAChatPutsAway() {
        let step = ToolRow(id: "t", name: "Bash", detail: "npm test", result: "ok", output: "ok", isError: false)
        let said = [ChatBlock(id: 0, kind: .user, text: "Go"), ChatBlock(id: 1, kind: .assistant, text: "Looking.")]
        let worked = said + (2..<30).map { id in
            var block = ChatBlock(id: id, kind: .tools, text: "")
            block.tools = [step]
            return block
        }
        func height(_ blocks: [ChatBlock], steps: Bool) -> CGFloat {
            NSHostingView(rootView: TranscriptStandIn(blocks: blocks, notice: nil, steps: steps).frame(width: 600).fixedSize()).fittingSize.height
        }
        XCTAssertEqual(height(worked, steps: false), height(said, steps: false))
        XCTAssertGreaterThan(height(worked, steps: true), 14 * 30)
    }

    /// In a low pane it shortened every message instead of showing the last one, as the page does.
    func testTheStandInShowsTheEndInALowPane() throws {
        let words = "The session ended after a minute because its lifetime was given in seconds. "
        let said = (0..<4).map { ChatBlock(id: $0, kind: $0 % 2 == 0 ? .user : .assistant, text: String(repeating: words, count: $0 % 2 == 0 ? 1 : 7)) }
        func end(_ blocks: [ChatBlock], height: CGFloat) throws -> Data {
            let view = NSHostingView(rootView: TranscriptStandIn(blocks: blocks, notice: nil).frame(width: 600, height: height))
            view.frame = NSRect(x: 0, y: 0, width: 600, height: height)
            view.layoutSubtreeIfNeeded()
            let lower = NSRect(x: 0, y: view.isFlipped ? height - 150 : 0, width: 600, height: 150)
            let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: lower))
            view.cacheDisplay(in: lower, to: picture)
            return try XCTUnwrap(picture.tiffRepresentation)
        }
        let low = try end(said, height: 180)
        XCTAssertEqual(low, try end(said, height: 700))
        XCTAssertNotEqual(low, try end([], height: 180))
    }

    /// "Copied" is longer than "Copy" and pushed what stands beside it to the right and back.
    func testCopyingAnAnswerMovesNothing() async throws {
        let page = try await loadPage()
        for font in ["system-ui", "Courier"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme({cards:true,chat:true,readingMode:'review',font:'\(font)'});
                  omux.render({session:'\(font)',status:null,going:false,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'assistant',text:'Done',model:'claude-opus-5-6',tokensOut:9,rev:0}]}});
                  const foot=document.querySelector('.assistant .foot'), copy=foot.querySelector('[data-act=copy]');
                  const places=()=>[foot, ...foot.querySelectorAll('span, button')].map(n=>{ const b=n.getBoundingClientRect(); return [b.left,b.right,b.height]; }).join();
                  const before=places(); copy.click();
                  return copy.textContent+' '+(places()===before);
                })()
                """)
            XCTAssertEqual(result, "Copied true", font)
        }
    }

    /// A message that is only a picture had an empty bubble under it, and put away it was nothing
    /// but that.
    func testAMessageThatIsOnlyAPictureHasNoEmptyBubble() async throws {
        let page = try await loadPage()
        for (look, expected) in [("{cards:true,chat:true}", "0, 0, shown, \"Picture\""), ("{cards:true}", "1, 1, shown, none"), ("{cards:false}", "0, 0, , none")] {
            let result = await page.run("""
                (() => {
                  const pic='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
                  const turn=(id,text)=>[{id,kind:'user',text,images:text?[]:[pic],rev:0},{id:id+1,kind:'assistant',text:'Yes',rev:0}];
                  omux.setTheme({...\(look),readingMode:'review'});
                  omux.render({session:JSON.stringify(\(look)),status:null,going:false,blocks:{full:true,total:8,blocks:[...turn(0,''),...turn(2,'Hi'),...turn(4,''),...turn(6,'')]}});
                  document.querySelector('.earlier:not([hidden])')?.click();
                  const bubble=id=>document.querySelector('[data-id="'+id+'"] .bubble'), folded=document.querySelector('[data-id="0"].turn-folded .bubble');
                  return [bubble(4).getClientRects().length, bubble(6).getClientRects().length, folded?.getClientRects().length ? 'shown' : '', getComputedStyle(bubble(0),'::after').content].join(', ');
                })()
                """)
            XCTAssertEqual(result, expected, look)
        }
    }

    /// A long command without a description was cut at the edge, and nothing told the rest of it.
    func testALongCommandIsReadInItsStep() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true,readingMode:'review'}", "{cards:true,readingMode:'review'}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme(\(look));
                  const long='xcodebuild -scheme omux '+'-destination "platform=macOS" '.repeat(5)+'test', short='git status';
                  const row=(id,command,more)=>({id,name:'Bash',detail:command,command,running:false,result:'ok',...more});
                  const tools=[row('quiet',long),row('loud',long,{output:'done'}),row('small',short),row('told',short,{output:'clean'})];
                  omux.render({session:JSON.stringify(\(look)),status:null,going:true,blocks:{full:true,total:3,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,tools},
                    {id:2,kind:'tools',rev:0,tools:[{id:'gemini',name:'run',detail:long,running:false,result:'ok'}]}]}});
                  return ['quiet','loud','small','told','gemini'].map(id=>{
                    const step=()=>document.querySelector('[data-row="'+id+'"]'), title=step().querySelector('.detail').title;
                    const says=title===long ? 'long' : title===short ? 'short' : title;
                    if (!step().matches('.expandable')) return says+' closed';
                    step().click();
                    const box=step().nextElementSibling;
                    return [says,box.querySelector('.ran code')?.textContent===long,!!box.querySelector('.ran .copy'),box.querySelector('.printed')?.textContent].join();
                  }).join(' ');
                })()
                """)
            XCTAssertEqual(result, "long,true,true, long,true,true,done short closed short,false,false,clean long closed", look)
        }
    }

    /// The search bar began left of the page, and code ended right of it.
    func testNothingRunsOffANarrowPane() async throws {
        let page = try await loadPage()
        for width in [293, 400, 440, 800] {
            page.view.frame.size.width = CGFloat(width)
            let result = await page.run("""
                (() => {
                  const out=[], inside=(name,node)=>{ const box=node.getBoundingClientRect(); if (box.left<0 || box.right>innerWidth || !box.width) out.push(name+' '+Math.round(box.left)+' to '+Math.round(box.right)); };
                  for (const look of [{cards:true,chat:true},{cards:true},{cards:false}]) {
                    omux.setTheme({...look,readingMode:'review',width:'narrow'});
                    const table='|'+' a wide column |'.repeat(9)+'\\n|'+'---|'.repeat(9)+'\\n|'+' unbreakable_name_here |'.repeat(9);
                    omux.render({session:JSON.stringify(look),status:null,going:false,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'assistant',text:'```\\n'+'let it = run() '.repeat(30)+'\\n```\\n\\n'+table,rev:0}]}});
                    for (const q of ['pre','table']) inside(q,document.querySelector('.assistant '+q));
                    omux.find(); inside('search',document.querySelector('.find')); inside('field',document.querySelector('.find input'));
                    if (document.querySelector('.find input').offsetWidth<80) out.push('short field');
                    document.querySelector('.find [data-close]').click();
                  }
                  return out.join('; ')||'inside';
                })()
                """)
            XCTAssertEqual(result, "inside", "\(width)")
        }
    }

    /// In a narrow pane the rows of /mcp kept their room for buttons nobody saw, not for the address.
    func testAnOverviewsRowsTellWhatTheyAreAboutInANarrowPane() async throws {
        let page = try await loadPage()
        page.view.frame.size.width = 400
        let window = FrontWindow(page)
        defer { window.close() }
        try await window.give(to: page.view)
        await page.render(body(blocks: """
            {"full":true,"total":1,"blocks":[{"id":0,"kind":"info","rev":0,"info":{"kind":"mcp","title":"MCP servers","rows":[
              {"name":"linear","detail":"https://mcp.linear.app/v1/server","state":"on","note":"user","actions":["disable","remove"]}]}}]}
            """))
        let result = await page.run("""
            (() => {
              const row=document.querySelector('.info-row'), at=q=>row.querySelector(q), box=q=>at(q).getBoundingClientRect();
              const whole=at('.detail').scrollWidth<=at('.detail').clientWidth, below=box('.detail').top>=box('.name').bottom-1;
              // The buttons show when the keyboard gets to them.
              const rest=at('.rest'), seen=[getComputedStyle(rest).opacity];
              rest.style.transition='none'; at('.rest button').focus(); seen.push(getComputedStyle(rest).opacity);
              return [whole,below,box('.rest').right<=row.getBoundingClientRect().right,box('.rest').left>=box('.name').left,...seen].join();
            })()
            """)
        XCTAssertEqual(result, "true,true,true,true,0,1")
    }

    /// "Sign in" was only there under the mouse, and how a server is stood in the grey word at the end.
    func testARowSaysHowItIsAndShowsWhatHelps() async throws {
        let page = try await loadPage(), session = UUID().uuidString
        func list(_ rows: String, checking: Bool = false) -> String {
            body(blocks: """
            {"full":\(!checking),"total":1,"blocks":[{"id":0,"kind":"info","rev":\(checking ? 1 : 0),"info":{"kind":"mcp","title":"MCP servers","summary":"2 set up","checking":\(checking),"form":"mcp","rows":[\(rows)]}}]}
            """, session: session)
        }
        let mail = #"{"name":"mail","detail":"https://mail.example","note":"All projects","arg":"user","state":"ask","status":"Needs sign-in","actions":["login","disable","remove"]}"#
        let shop = #"{"name":"shop","detail":"npx shop","note":"All projects","arg":"user","state":"on","status":"Connected · 3 tools","actions":["reconnect","disable","remove"]}"#
        let open = #"{"name":"open","detail":"HTTP","note":"Shared","arg":"omux-shared","state":"on","status":"Connected","actions":["login"]}"#
        await page.render(list(shop + "," + mail + "," + open))
        let shown = await page.run("""
            [...document.querySelectorAll('.info-row')].map(r=>[r.querySelector('.name').textContent, r.querySelector('.how').textContent,
              [...r.querySelectorAll('button')].filter(b=>!b.closest('.rest')).map(b=>b.textContent).join('/')].join()).join('; ')
            """)
        XCTAssertEqual(shown, "shop,Connected · 3 tools,; mail,Needs sign-in,Sign in; open,Connected,", "one that works asks for nothing")
        await page.render(list(shop + "," + mail))
        // The question stays with its server when the rows change places, and what is typed in the form stays too.
        _ = await page.run("""
            document.querySelector('[data-add]').click();
            const name=document.querySelector('.info-form [name=name]'); name.value='notes'; name.focus(); name.setSelectionRange(2,3);
            document.querySelectorAll('.info-row')[0].querySelector('[data-action=remove]').click(); 1
            """)
        await page.render(list(mail + "," + shop, checking: true))
        let after = await page.run("""
            [[...document.querySelectorAll('.info-row')].map(r=>r.querySelector('.name').textContent+(r.querySelector('.confirm')?'?':'')).join(),
             document.querySelector('.info-form [name=name]').value, document.querySelector('.info-head .summary').textContent].join('; ')
            """)
        XCTAssertEqual(after, "mail,shop?; notes; 2 set up · checking…")
    }

    /// Every task was grey, the one being worked on as well.
    func testTheTaskBeingWorkedOnStandsOut() async throws {
        let page = try await loadPage()
        await page.render(body(blocks: """
            {"full":true,"total":1,"blocks":[{"id":0,"kind":"todos","rev":0,"todos":[{"text":"One","status":"completed"},{"text":"Two","status":"in_progress"},{"text":"Three","status":"pending"}]}]}
            """))
        let result = await page.run("""
            (() => {
              const [done,doing,next]=[...document.querySelectorAll('.todo')].map(n=>getComputedStyle(n.lastElementChild).color);
              return [done===next, doing===next, doing===getComputedStyle(document.body).color].join();
            })()
            """)
        XCTAssertEqual(result, "true,false,true")
    }

    /// Once answered, a plan could no longer be read: its step showed the agent's raw answer, or nothing.
    func testAPlanIsReadInItsStepOnceItIsAnswered() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true,readingMode:'review'}", "{cards:true,readingMode:'review'}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme(\(look));
                  const plan='## Sign in\\n\\n1. Add the **token**\\n2. Test it <img src=x onerror=alert(1)>';
                  const row=(id,more)=>({id,name:'ExitPlanMode',detail:'',running:false,...more});
                  const tools=[row('yes',{new:plan,result:'7 lines',output:'User has approved your plan.'}),row('no',{new:plan,isError:true,result:'Declined',trouble:'Shorter, please'}),
                    row('asking',{new:plan,running:true}),row('old',{trimmed:true,result:'Done'})];
                  omux.render({session:JSON.stringify(\(look)),status:null,going:true,blocks:{full:true,total:2,blocks:[{id:0,kind:'user',text:'Plan it',rev:0},{id:1,kind:'tools',rev:0,tools}]}});
                  const shown=['yes','no','asking','old'].map(id=>{
                    const step=()=>document.querySelector('[data-row="'+id+'"]');
                    if (step().nextElementSibling?.matches('.output')) return 'open by itself';
                    if (!step().matches('.expandable')) return 'closed '+step().querySelector('.detail').parentElement.textContent.includes('Plan');
                    step().click();
                    const box=step().nextElementSibling;
                    const read=[box.querySelectorAll('h2').length,box.querySelectorAll('ol > li').length,box.querySelector('strong')?.textContent,box.querySelectorAll('[onerror]').length,getComputedStyle(box).fontFamily===getComputedStyle(document.body).fontFamily,box.scrollHeight<=box.clientHeight,box.textContent.includes('approved')].join();
                    step().click();
                    return read;
                  });
                  return shown.join(' ');
                })()
                """)
            XCTAssertEqual(result, Array(repeating: "1,2,token,0,true,true,false", count: 3).joined(separator: " ") + " closed true", look)
        }
    }

    /// Marking a sentence in a thought to copy it folded the thought away.
    func testOnlyTheHeadOfAThoughtOpensAndClosesIt() async throws {
        let page = try await loadPage()
        await page.render(body(blocks: """
            {"full":true,"total":2,"blocks":[{"id":0,"kind":"thinking","text":"First this, then that.","rev":0},{"id":1,"kind":"summary","text":"What was said before.","rev":0}]}
            """))
        let result = await page.run("""
            [0,1].map(id=>{
              const at=q=>document.querySelector('[data-id="'+id+'"]'+q), seen=[];
              at(' .head').click(); seen.push(!!at(' .body'));
              at(' .body p').click(); at(' .body').click(); seen.push(!!at(' .body'));
              seen.push(getComputedStyle(at(' .head')).cursor, getComputedStyle(at(' .body p')).cursor);
              at(' .head').click(); seen.push(!!at(' .body'));
              return seen.join();
            }).join(' ')
            """)
        XCTAssertEqual(result, "true,true,pointer,auto,false true,true,pointer,auto,false")
    }

    /// A question with a pasted log took many screens, each time one went back to its answer.
    func testALongMessageShowsItsFirstLinesUntilTheRestIsAskedFor() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true}", "{cards:true}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme({...\(look),readingMode:'review',width:'narrow'});
                  const log='Why is this slow?\\n'+Array.from({length:300},(_,i)=>'request '+i).join('\\n');
                  const say=(id,kind,text,more)=>({id,kind,text,rev:0,...more});
                  const draw=(name,full,...list)=>omux.render({session:name+JSON.stringify(\(look)),status:null,going:false,blocks:{full,total:3,blocks:list}});
                  const all=[say(0,'user',log,{pending:'sent'}),say(1,'assistant','Because.'),say(2,'user','Thanks')];
                  const node=()=>document.querySelector('[data-id="0"]'), bubble=()=>node().querySelector('.bubble'), button=()=>node().querySelector('.show-all');
                  const now=()=>[bubble().offsetHeight<360 && bubble().scrollHeight>4000 ? 'cut' : bubble().offsetHeight>4000 ? 'whole' : bubble().offsetHeight<30 ? 'line' : bubble().offsetHeight,button()?.getClientRects().length ? button().textContent : '-'].join(' ');
                  const seen=[], tall=()=>document.getElementById('list').offsetHeight;
                  draw('a',true,...all);
                  seen.push(now());
                  // The agent's record of it takes the place of what was drawn when it was sent.
                  const before=bubble().offsetHeight;
                  draw('a',false,say(0,'user',log,{rev:1}));
                  seen.push(now(), bubble().offsetHeight===before);
                  const room=tall();
                  draw('a',false,say(0,'user',log,{rev:2}));
                  seen.push(tall()===room);
                  // Opened it grows downwards, and cut again from its end it comes back into view.
                  const top=()=>Math.round(node().getBoundingClientRect().top);
                  scrollTo(0,15); const at=top();
                  button().click(); seen.push(now(),top()===at);
                  draw('a',false,say(0,'user',log,{rev:3})); seen.push(now());
                  draw('b',true,say(0,'user','Else'),say(1,'assistant','Yes'),say(2,'user','Thanks')); seen.push(!!button());
                  draw('a',true,...all); seen.push(now());
                  scrollTo(0,document.body.scrollHeight); const gone=top();
                  button().click(); seen.push(now(),gone<-3000 && top()>=0 && top()<200);
                  if (\(look).cards && !\(look).chat) { node().click(); seen.push(now()); node().click(); }
                  // The search looks behind the cut, and leaves a message alone whose first lines have the word.
                  const input=document.querySelector('.find input'), search=q=>{ input.value=q; input.dispatchEvent(new Event('input')); };
                  omux.find(); search('slow'); seen.push(now()); search('request 250'); seen.push(now());
                  const hit=document.querySelector('mark.current').getBoundingClientRect();
                  seen.push(hit.top>0 && hit.bottom<innerHeight);
                  document.querySelector('.find [data-close]').click(); seen.push(now());
                  return seen.join(', ');
                })()
                """)
            let cards = look == "{cards:true}" ? "line -, " : ""
            XCTAssertEqual(result, "cut Show all, cut Show all, true, true, whole Show less, true, whole Show less, false, whole Show less, cut Show all, true, "
                + cards + "cut Show all, whole Show less, true, whole Show less", look)
        }
    }

    /// Which message is long is counted, not measured: one that is cut must have more to show.
    func testNoMessageIsCutThatWouldFit() async throws {
        let page = try await loadPage()
        for (width, setting) in [(400, "narrow"), (900, "narrow"), (2400, "wide"), (2400, "full")] {
            page.view.frame.size.width = CGFloat(width)
            let result = await page.run("""
                (() => {
                  const prose='The quick little fix is still in the list of all it will take. ', wrong=[];
                  let cut=0;
                  for (const look of [{cards:true,chat:true},{cards:true},{cards:false}]) {
                    omux.setTheme({...look,readingMode:'review',width:'\(setting)'});
                    const texts=['a\\n'.repeat(24)+'b','a\\n'.repeat(20)+'b',prose.repeat(60),prose.repeat(150),prose.repeat(20),'word\\n\\n'.repeat(13)];
                    texts.forEach((text,i)=>{
                      omux.render({session:JSON.stringify(look)+i,status:null,going:false,blocks:{full:true,total:1,blocks:[{id:0,kind:'user',text,rev:0}]}});
                      const node=document.querySelector('.user'), bubble=node.querySelector('.bubble');
                      if (!node.matches('.cut')) return;
                      cut++;
                      if (bubble.scrollHeight<bubble.offsetHeight+60) wrong.push(JSON.stringify(look)+' '+i);
                    });
                  }
                  return wrong.join('; ')||'fine '+(cut>5);
                })()
                """)
            XCTAssertEqual(result, "fine true", "\(width) \(setting)")
        }
    }

    /// The page is told of a theme when its text is another one. The same theme used to read
    /// differently each time, so every update came with one, and all messages were gone through.
    func testTheSameThemeReadsTheSame() {
        let texts = Set((0..<40).map { _ in TranscriptWebView.Coordinator.themeJSON(.black, style: TranscriptStyle()) })
        XCTAssertEqual(texts.count, 1)
    }

    /// The colours of the dark theme stood on light pages: "Waiting for your answer" had 2 to 1.
    func testTheStatusColoursCanBeReadOnALightPage() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const colour=s=>{ const v=s.match(/[\\d.]+/g).map(Number); return s.startsWith('color') ? v.map((x,i)=>i<3?x*255:x) : v; };
              const over=(t,b)=>b.map((x,i)=>(t[3]??1)*t[i]+(1-(t[3]??1))*x);
              const light=c=>c.slice(0,3).map(v=>v/255).map(v=>v<=0.04045?v/12.92:((v+0.055)/1.055)**2.4).reduce((n,v,i)=>n+v*[0.2126,0.7152,0.0722][i],0);
              const behind=n=>{ const all=[]; for (;n;n=n.parentElement) all.unshift(colour(getComputedStyle(n).backgroundColor)); return all.reduce((b,t)=>over(t,b),[255,255,255]); };
              const contrast=n=>{ const [a,b]=[colour(getComputedStyle(n).color),behind(n)].map(light).sort((x,y)=>y-x); return (a+0.05)/(b+0.05); };
              const row=(name,more)=>({id:name,name,detail:name,result:'ok',running:false,...more});
              const tools=[row('Edit',{path:'/a',old:'a',new:'b'}),row('Bash'),row('Task'),row('Skill'),row('Grep',{running:true,result:undefined}),row('Fetch',{isError:true,trouble:'No answer'})];
              const pale=[], seen=new Set();
              for (const look of [{cards:true,chat:true},{cards:true},{cards:false}]) for (const state of ['blocked','error','done']) {
                omux.setTheme({...look,dark:false,bg:'#FCFDFD',fg:'#161B20',readingMode:'review'});
                omux.render({session:JSON.stringify(look),status:{state},going:state==='blocked',blocks:{full:true,total:3,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,tools},{id:2,kind:'user',text:'Next',pending:'queued',rev:0}]}});
                document.querySelectorAll('.step-toggle[aria-expanded=false]').forEach(b=>b.click());
                document.querySelectorAll('.fold').forEach(f=>f.click());
                for (const q of ['.tag','.meta .add','.meta .del','.meta.error','.running','.status','.pending.queued']) for (const n of document.querySelectorAll(q)) {
                  if (!n.getClientRects().length || n.matches('.tag.read')) continue;
                  seen.add(q);
                  if (contrast(n)<4.5) pale.push(n.className+' '+contrast(n).toFixed(2));
                }
              }
              // The hit the search is at stands out from the others, whatever the palette.
              for (const colorBlind of [true,false]) for (const dark of [true,false]) {
                omux.setTheme({cards:false,dark,colorBlind});
                const marks=document.createElement('p'); marks.innerHTML='<mark class="hit">a</mark><mark class="hit current">b</mark>'; document.body.append(marks);
                const [one,now]=[...marks.children].map(n=>getComputedStyle(n).backgroundColor);
                if (one===now || contrast(marks.lastChild)<7) pale.push('mark '+now);
                marks.remove();
              }
              return pale.length ? pale.join('; ') : String(seen.size);
            })()
            """)
        XCTAssertEqual(result, "7")
    }

    /// A click into the conversation, then the next message typed: its letters were lost.
    func testALetterTypedOnThePageIsTheMessages() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const press=(key,more,at=document.body)=>!at.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true,...more}));
              const taken=['a','Ü','?','@','😀'].map(key=>press(key)).concat(press('@',{altKey:true}));
              const left=[' ','\\u00a0','Dead','Enter','Tab','ArrowDown','Shift'].map(key=>press(key)).concat(press('c',{metaKey:true}),press('a',{ctrlKey:true}));
              const at=html=>{ const node=document.createElement('div'); node.innerHTML=html; document.body.append(node); const was=press('x',{},node.firstChild); node.remove(); return was; };
              left.push(...['<input>','<button>b</button>','<select><option>o</select>','<textarea></textarea>'].map(at));
              omux.find(); left.push(press('x')); document.querySelector('.find [data-close]').click();
              const viewer=document.querySelector('.viewer'); viewer.hidden=false; left.push(press('x')); viewer.hidden=true;
              return [taken.every(Boolean),left.some(Boolean),left.length].join();
            })()
            """)
        XCTAssertEqual(result, "true,false,15")
        XCTAssertEqual(page.messages.filter { $0["type"] as? String == "compose" }.compactMap { $0["text"] as? String }, ["a", "Ü", "?", "@", "😀", "@"])
    }

    /// A step whose result never came, because the agent was stopped or quit, went on turning in
    /// a conversation long over.
    func testAStepTheAgentNeverFinishedFoldsAwayAndNothingTurns() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true,readingMode:'review'}", "{cards:true,readingMode:'review'}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  const look=\(look); omux.setTheme(look);
                  const steps=(id,n)=>({id,kind:'tools',rev:0,tools:Array.from({length:n},(_,i)=>({id:id+'-'+i,name:'Bash',detail:'step',running:!i,result:i?'ok':undefined}))});
                  const say=(id,kind)=>({id,kind,text:'Words',rev:0});
                  const blocks=[say(0,'user'),steps(1,1),say(2,'assistant'),say(3,'user'),steps(4,9),say(5,'assistant')];
                  const draw=(list,going)=>omux.render({session:JSON.stringify(look),status:going?{state:'working'}:null,going,blocks:{full:true,total:list.length,blocks:list}});
                  const shown=q=>[...document.querySelectorAll(q)].filter(n=>n.getClientRects().length).length;
                  draw(blocks,false);
                  if (look.cards && shown('.tools')) return 'steps not folded';
                  document.querySelectorAll('.step-toggle').forEach(b=>b.click());
                  if (shown('.tools')!==2 || shown('.spin') || shown('.running')) return 'still turning';
                  // The turn under way keeps its own, and only that one.
                  draw([...blocks,say(6,'user'),steps(7,9)],true);
                  document.querySelectorAll('.step-toggle[aria-expanded=false]').forEach(b=>b.click());
                  const at=[...document.querySelectorAll('.running')].filter(n=>n.getClientRects().length).map(n=>n.closest('[data-id]').dataset.id+n.textContent);
                  document.querySelectorAll('.fold').forEach(f=>f.click());
                  return at.at(-1)==='7 · 1 running' && (!look.cards || at.length===1) && document.querySelector('[data-id="7"] .spin').getClientRects().length ? 'ok' : 'under way: '+at;
                })()
                """)
            XCTAssertEqual(result, "ok", look)
        }
    }

    /// The output being read went back to its first line with the agent's next step.
    func testAnOpenedOutputStaysWhereItIsRead() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const log=Array.from({length:80},(_,i)=>'line '+i).join('\\n'), wide=n=>Array.from({length:8},(_,i)=>(n+i+' ').repeat(400)).join('\\n');
              const row=(id,more)=>({id,name:'Bash',detail:id,result:'ok',running:false,...more});
              let rev=0;
              const draw=rows=>omux.render({session:'a',status:{state:'working'},going:true,blocks:{full:false,total:2,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:rev++,tools:rows}]}});
              const box=id=>document.querySelector('[data-row="'+id+'"]').nextElementSibling, open=id=>document.querySelector('[data-row="'+id+'"]').click();
              const edit={name:'Edit',path:'/a',old:log,new:log.replaceAll('line','row')}, run=n=>row('c',{running:true,result:undefined,output:wide(n)});
              draw([row('a',{output:log}),row('b',edit),run('x')]);
              document.querySelector('.status .step-toggle').click();
              ['a','b','c'].forEach(open);
              box('a').scrollTop=150; box('b').scrollTop=90; box('c').scrollTop=9999;
              const end=()=>box('c').scrollTop>0 && box('c').scrollTop+box('c').clientHeight>=box('c').scrollHeight-2;
              const at=()=>[box('a').scrollTop,box('b').scrollTop,end()].join();
              const was=at();
              draw([row('a',{output:log}),row('b',edit),run('longer'),row('d',{output:'x'})]);
              const later=at();
              open('d');
              omux.setTheme({cards:true,chat:true,readingMode:'focus'});
              return [was,later,at()].join(' ');
            })()
            """)
        XCTAssertEqual(result, "150,90,true 150,90,true 150,90,true")
    }

    /// The prompt that hands a conversation over names a file; the chat shows whose it was and
    /// what the user wrote.
    func testAHandoffShowsTheUsersWordsOnly() async throws {
        let page = try await loadPage()
        let file = "/var/folders/x/T/omux-handoff/A.md"
        let result = await page.run("""
            (() => {
              const lead='Continue my work from a conversation with Claude Code in this folder. Read \(file) first: it has the conversation so far and the files touched.';
              const back='I continued this work with Codex in this folder since your last turn. Read \(file) first: it has what happened meanwhile and the files touched.';
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              omux.render({session:'h',status:{state:'idle'},blocks:{full:true,total:4,blocks:[
                {id:0,kind:'user',text:lead+' Then go on with this message: add tests\\nand docs',rev:0},{id:1,kind:'assistant',text:'Ok',rev:0},
                {id:2,kind:'user',text:back+' Then carry on from the last request: fix it',rev:0},{id:3,kind:'user',text:'Continue my work',rev:0}]}});
              return [...document.querySelectorAll('.user')].map(u=>(u.querySelector('.handed')?.textContent||'-')+'|'+u.querySelector('.bubble').textContent).join(';');
            })()
            """)
        XCTAssertEqual(result, "Continues from Claude Code|add tests\nand docs;Carries on from Codex|fix it;-|Continue my work")
    }

    /// After a switch the turns before it still belong to the agent that answered them.
    func testEachTurnNamesTheAgentThatAnsweredIt() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              const back='I continued this work with Codex in this folder since your last turn. Read /T/omux-handoff/A.md first: it has what happened meanwhile and the files touched. Then go on with this message: ';
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              omux.render({session:'w',agent:'claude',agentName:'Claude Code',status:{state:'idle'},blocks:{full:true,total:6,blocks:[
                {id:0,kind:'user',text:'one',rev:0},{id:1,kind:'assistant',text:'from Codex',rev:0},{id:2,kind:'note',text:'Continued with Claude Code after Codex',rev:0},
                {id:3,kind:'user',text:back+'two',rev:0},{id:4,kind:'assistant',text:'from Claude',rev:0},{id:5,kind:'note',text:'Worked for 2s',rev:0}]}});
              return [...document.querySelectorAll('.turn-lead')].map(l=>l.querySelector('.agent').textContent+'/'+l.querySelector('.agent-mark').className.split(' ')[1]).join()+' '+document.querySelectorAll('.handed').length;
            })()
            """)
        XCTAssertEqual(result, "Codex/codex,Claude Code/claude 0")
    }

    /// The reply being written goes in the update that brings its record, not one look later.
    func testAReplyIsShownOnceWhenItsRecordArrives() {
        XCTAssertTrue(TranscriptPanel.isRecorded("I will look at the files.", last: "I will look at the files."))
        XCTAssertTrue(TranscriptPanel.isRecorded("One line\nand another", last: "One line and another\n\nMore"))
        XCTAssertFalse(TranscriptPanel.isRecorded("Now the notes.", last: "I will look at the files."))
        XCTAssertFalse(TranscriptPanel.isRecorded("Now the notes.", last: nil))
        XCTAssertFalse(TranscriptPanel.isRecorded("", last: "Anything"))
    }

    func testChatPutsOlderTurnsBehindOneLine() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true,readingMode:'review'});
              const blocks=[{id:0,kind:'note',text:'Resumed',rev:0}];
              for (let i=0;i<5;i++) blocks.push({id:blocks.length,kind:'user',text:'Question '+i,rev:0},{id:blocks.length+1,kind:'assistant',text:'Answer '+i,rev:0});
              omux.render({session:'a',agentName:'Codex',blocks:{full:true,total:blocks.length,blocks}});
              const line=document.querySelector('.earlier');
              const shown=q=>[...document.querySelectorAll(q)].filter(n=>n.getClientRects().length).map(n=>n.textContent.trim()).join();
              if (line.hidden || line.textContent !== '3 earlier messages') return 'line ' + line.textContent;
              if (shown('.bubble') !== 'Question 3,Question 4' || shown('.note')) return 'closed ' + shown('.bubble');
              // A click on a request in full leaves it as it is.
              [...document.querySelectorAll('.bubble')].at(-1).click();
              if (shown('.assistant .body') !== 'Answer 3,Answer 4') return 'folded by a click';
              line.click();
              if (shown('.bubble').split(',').length !== 5 || line.textContent !== 'Hide earlier messages') return 'list';
              if (shown('.assistant .body') !== 'Answer 3,Answer 4') return 'list shows answers';
              document.querySelector('.bubble').click();
              if (shown('.assistant .body') !== 'Answer 0,Answer 3,Answer 4') return 'open one';
              line.click();
              if (shown('.bubble') !== 'Question 3,Question 4') return 'closed again';
              // Find opens the turn its match is in.
              omux.find();
              const input=document.querySelector('.find input');
              input.value='Answer 1'; input.dispatchEvent(new Event('input'));
              if (!document.querySelector('mark.current')?.getClientRects().length) return 'find';
              return line.textContent;
            })()
            """)
        XCTAssertEqual(result, "2 earlier messages")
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

    /// An agent sent on with a message ran for hours, and stood under every new request.
    func testARunningAgentStaysWithTheTurnThatSentItOn() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'review'});
              const agent = {id:'agent-a1',description:'Two films',activity:'Read',finished:false,fresh:false};
              const twin = {...agent, id:'agent-b2'};
              const start = [{id:0,kind:'user',text:'First'},
                {id:1,kind:'tools',tools:[{id:'t1',name:'Agent',detail:'Two films',agent:'a1',result:'Done'},{id:'t2',name:'Agent',detail:'Two films',agent:'b2',result:'Done'}]}];
              const later = [{id:2,kind:'user',text:'Go on'}, {id:3,kind:'tools',tools:[{id:'t3',name:'SendMessage',detail:'',agent:'a1',result:'Done'}]}];
              const last = [{id:4,kind:'user',text:'Something else'}];
              const at = () => [...document.querySelectorAll('.turn-head')].map(h => [...h.querySelectorAll(':scope > .turn-agents [data-agent]')].map(b => b.dataset.agent).join('+')).join('|');
              const show = (session, agents, blocks) => { omux.render({session,agents,blocks:{full:true,total:blocks.length,blocks:blocks.map((b,id)=>({...b,id}))}}); return at(); };
              return [show('a', [agent, twin], [...start, ...last]), show('b', [agent, twin], [...start, ...later, ...last]),
                      show('c', [agent], last), show('d', [{...agent, fresh:true}], last)].join(' ');
            })()
            """)
        XCTAssertEqual(result, "agent-a1+agent-b2| agent-b2|agent-a1|  agent-a1")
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

    /// A finished turn has no line of its own in a chat, unless it left something running.
    func testAChatSaysWhatATurnLeftRunning() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,chat:true});
              const draw=status=>omux.render({session:'a',agentName:'Claude Code',status,blocks:{full:true,total:2,blocks:[
                {id:0,kind:'user',text:'Start it',rev:0},{id:1,kind:'assistant',text:'It runs.',rev:0}]}});
              const seen=()=>[...document.querySelectorAll('.status > *')].filter(n=>n.getClientRects().length).map(n=>n.textContent).join();
              draw({state:'done',workedFor:'9s'}); const plain=seen();
              draw({state:'done',workedFor:'9s',detail:'npm run <b>dev</b>'});
              return plain + '|' + seen();
            })()
            """)
        XCTAssertEqual(result, "|Still running: npm run <b>dev</b>")
    }

    /// After /rewind the page drops the turns that were left, and draws what comes in their place.
    func testTurnsLeftBehindLeaveThePage() async throws {
        let page = try await loadPage()
        let m = SessionTranscript(tab: TabItem(name: "t"), provider: .claude, claudeFile: { nil }, codexThread: { nil })
        func turn(_ id: String, after parent: String, _ text: String) -> [[String: Any]] {
            [object(#"{"type":"user","uuid":"p\#(id)","parentUuid":\#(parent),"message":{"role":"user","content":"\#(text)"}}"#),
             object(#"{"type":"assistant","uuid":"r\#(id)","parentUuid":"p\#(id)","message":{"id":"m\#(id)","role":"assistant","content":[{"type":"text","text":"Answer \#(text)"}]}}"#)]
        }
        var sent = -1
        func draw() async -> String {
            let update = m.delta(since: sent) ?? "null"
            sent = m.version
            await page.render("{\"blocks\":\(update),\"session\":\"a\",\"name\":\"t\",\"agents\":[],\"status\":null}")
            return await page.run("[...document.querySelectorAll('#list > .user, #list > .assistant')].map(n => n.textContent.match(/Answer \\w+|one|two|three|four|five/)[0]).join()")
        }
        m.ingest(turn("1", after: "null", "one") + turn("2", after: "\"r1\"", "two") + turn("3", after: "\"r2\"", "three"))
        let before = await draw()
        XCTAssertEqual(before, "one,Answer one,two,Answer two,three,Answer three")
        let records = turn("4", after: "\"r1\"", "four")
        m.ingest([records[0]])
        let rewound = await draw()
        XCTAssertEqual(rewound, "one,Answer one,four")
        m.ingest([records[1]])
        let answered = await draw()
        XCTAssertEqual(answered, "one,Answer one,four,Answer four")
        // Both at once: a block the page never saw go stands where another one stood.
        m.ingest(turn("5", after: "\"r1\"", "five"))
        let together = await draw()
        XCTAssertEqual(together, "one,Answer one,five,Answer five")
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

    /// Codex's plan is an answer in a frame, which grows with it and is only the plan's own.
    func testAPlanIsAnAnswerInAFrame() async throws {
        let page = try await loadPage()
        let result = await page.run("""
            (() => {
              omux.setTheme({cards:true,readingMode:'focus',chat:true});
              const user = {id:0,rev:0,kind:'user',text:'Plan it'}, reply = (id, rev, text, plan) => ({id,rev,kind:'assistant',text,...(plan ? {plan:true} : {})});
              const show = (blocks, full = false) => omux.render({session:'a',blocks:{full,total:3,blocks}});
              show([user, reply(1,0,'Here it is.'), reply(2,0,'# Fix',true)], true);
              const body = document.querySelector('.plan > .body');
              show([reply(2,1,'# Fix the header\\n\\n1. Read it',true)]);
              const kept = body.isConnected && body.firstElementChild.className === 'plan-head' && body.querySelectorAll('li').length === 1;
              show([reply(1,1,'# Fix the header',true), reply(2,2,'Done.')]);
              return [kept, document.querySelectorAll('.plan').length, document.querySelector('[data-id="1"]').className.includes('plan'), document.querySelector('[data-id="2"] .plan-head') === null].join();
            })()
            """)
        XCTAssertEqual(result, "true,1,true,true")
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

    /// The way to a commit stands on the last turn's line, for as long as there is something to commit.
    func testTheLastTurnOffersACommit() async throws {
        let page = try await loadPage()
        func turn(_ id: Int) -> [ChatBlock] {
            [.init(id: id, kind: .user, text: "Do this"),
             .init(id: id + 1, kind: .tools, text: "", tools: [.init(id: "t\(id)", name: "Edit", detail: "main", result: "OK", old: "a", new: "b", path: "main.swift")]),
             .init(id: id + 2, kind: .assistant, text: "Changed it")]
        }
        let input = try body(of: turn(0) + turn(3)), offering = input.replacingOccurrences(of: "\"git\":false", with: "\"git\":true,\"commit\":true")
        _ = await page.run("omux.setTheme({cards:true,style:'chat',readingMode:'review'}); omux.render(\(input)); 'ok'")
        let none = await page.count(".turn-commit")
        XCTAssertEqual(none, 0)
        _ = await page.run("omux.render(\(offering)); document.querySelector('.turn-commit').click(); 'ok'")
        let one = await page.count(".turn-commit")
        XCTAssertEqual(one, 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(page.messages.last?["type"] as? String, "commit")
        XCTAssertEqual(page.messages.last?["session"] as? String, object(input)["session"] as? String)
        _ = await page.run("omux.render(\(input)); 'ok'")
        let gone = await page.count(".turn-commit")
        XCTAssertEqual(gone, 0)
    }

    /// The chat said "11:06 PM" beside a card that said "23:06".
    func testTimesAreInTheClockOfTheMac() async throws {
        let page = try await loadPage()
        let late = Calendar.current.date(bySettingHour: 23, minute: 6, second: 0, of: Date())!, midnight = Calendar.current.startOfDay(for: Date())
        for (clock, times) in [("true", "23:06,00:00"), ("false", "11:06 PM,12:00 AM")] {
            let input = try body(of: [.init(id: 0, kind: .user, text: "One", time: late), .init(id: 1, kind: .user, text: "Two", time: midnight)])
            let shown = await page.run("omux.setTheme({cards:true,style:'chat',clock24:\(clock)}); omux.render(\(input)); [...document.querySelectorAll('.time')].map(t => t.textContent.replace(/\\s/g, ' ')).join()")
            XCTAssertEqual(shown, times)
        }
    }

    /// A message has the way back to it once the agent has it, and what would go is quiet while it is asked.
    func testMessagesHaveTheWayBack() async throws {
        let page = try await loadPage()
        var sent = ChatBlock(id: 3, kind: .user, text: "Three")
        sent.pending = .sent
        let blocks: [ChatBlock] = [.init(id: 0, kind: .user, text: "One"), .init(id: 1, kind: .user, text: "Two"), .init(id: 2, kind: .assistant, text: "Answer"), sent]
        let session = UUID().uuidString
        func input(_ blocks: [ChatBlock]?, _ more: String) throws -> String {
            let list = try blocks.map { list in
                "{\"full\":true,\"total\":\(list.count),\"blocks\":[" + (try list.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: ",")) + "]}"
            } ?? "null"
            return body(blocks: list, session: session).replacingOccurrences(of: "\"git\":false", with: "\"git\":false" + more)
        }
        let shown = "[...document.querySelectorAll('.go-back')].filter(b => getComputedStyle(b).display !== 'none').map(b => b.closest('.user').querySelector('.bubble').textContent).join()"
        for style in ["chat", "cards"] {
            _ = await page.run("omux.setTheme({cards:true,style:'\(style)',readingMode:'review'}); omux.render(\(try input(blocks, ""))); 'ok'")
            let none = await page.run(shown)
            XCTAssertEqual(none, "", "not on another machine")
            _ = await page.run("omux.render(\(try input(nil, ",\"back\":1"))); 'ok'")
            let some = await page.run(shown)
            XCTAssertEqual(some, "Two", "the first one was said to another agent, the last one is still on its way")
            _ = await page.run("document.querySelectorAll('.go-back')[1].click(); 'ok'")
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(page.messages.last?["type"] as? String, "back")
            XCTAssertEqual(page.messages.last?["id"] as? Int, 1)
            // Asked: that message and what follows are quiet, and nothing else.
            _ = await page.run("omux.render(\(try input(nil, ",\"back\":1,\"leaving\":1"))); 'ok'")
            let leaving = await page.run("[...document.querySelectorAll('#list > .user, #list > .assistant')].map(n => n.classList.contains('leaving') ? 1 : 0).join('')")
            XCTAssertEqual(leaving, "0111")
            _ = await page.run("omux.render(\(try input(nil, ",\"back\":1"))); 'ok'")
            let after = await page.count(".leaving")
            XCTAssertEqual(after, 0)
        }
        // Its record is in: the same bubble gets its button.
        _ = await page.run("omux.render(\(try input(Array(blocks[..<3]) + [.init(id: 3, kind: .user, text: "Three", rev: 1)], ",\"back\":1").replacingOccurrences(of: "\"full\":true", with: "\"full\":false"))); 'ok'")
        let arrived = await page.run(shown)
        XCTAssertEqual(arrived, "Two,Three")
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

    /// A column of numbers next to a long text was squeezed until "346" stood on two lines.
    func testWordsStayWholeInATable() async throws {
        let page = try await loadPage()
        let long = String(repeating: "Metin ve tuş gönderme, izin ve sorulara cevap verme. ", count: 4)
        let path = "/Users/someone/Desktop/project/Sources/app/" + String(repeating: "folder/", count: 20) + "file.swift"
        let reply = "| Dosya | Satır | İçinde ne var |\n|---|---|---|\n| `Store+Conversations.swift` | 346 | \(long) |\n| a | 1 | `\(path)` |"
        await page.render(try body(of: [ChatBlock(id: 0, kind: .assistant, text: reply)]))
        for look in ["cards", "chat"] {
            let lines = await page.run("""
                document.body.classList.toggle('chat', '\(look)' === 'chat'); document.body.classList.toggle('cards', '\(look)' === 'cards');
                [...document.querySelectorAll('#list th, #list td')].map(c => { const r = document.createRange(); r.selectNodeContents(c);
                  return new Set([...r.getClientRects()].map(x => Math.round(x.bottom / 6))).size }).join(' ')
                """)
            let counts = lines.split(separator: " ").compactMap { Int($0) }
            XCTAssertEqual(counts.count, 9, lines)
            guard counts.count == 9 else { continue }
            XCTAssertEqual([counts[1], counts[4], counts[7]], [1, 1, 1], "the numbers, in \(look): \(lines)")
            XCTAssertLessThanOrEqual(counts[3], 2, "the file's name, in \(look): \(lines)")
            XCTAssertGreaterThan(counts[8], 1, "a long path still breaks")
            let fits = await page.run("String((t => t.scrollWidth <= t.clientWidth + 1)(document.querySelector('#list table')))")
            XCTAssertEqual(fits, "true", "nothing to scroll, in \(look)")
        }
    }

    /// The page leaves finished turns alone while the agent works. Whatever happens to one all the
    /// same (a late result, a sub-agent, a fold, another agent taking over) it must read as it
    /// would drawn from nothing: a few hundred random changes, each compared with a full drawing.
    func testAFinishedTurnThatIsLeftAloneIsNeverOutOfDate() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true}", "{cards:true}"] {
            let result = await page.run("""
                (function () {
                  let seed = 11; const rnd = n => { seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) % n; };
                  const look = \(look); omux.setTheme({cards:false}); omux.setTheme(look);
                  const list = document.getElementById('list'), session = 'left-alone-' + JSON.stringify(look);
                  const blocks = []; let agents = [], status = null, agentName = 'Claude Code', git = false;
                  const row = i => ({id: 'r' + i, name: ['Bash', 'Edit', 'Read'][i % 3], detail: 'step ' + i, path: '/p/f' + (i % 4) + '.swift',
                    old: i % 3 === 1 ? 'a\\nb' : null, new: i % 3 === 1 ? 'a\\nb\\nc' : null, running: false, isError: false, result: 'Done',
                    output: i % 6 === 0 ? 'Executed ' + (i + 1) + ' tests, with 0 failures' : 'out'});
                  const make = kind => { const id = blocks.length, b = {id, rev: 0, kind, text: kind + ' ' + id};
                    if (kind === 'tools') b.tools = [row(id * 3), row(id * 3 + 1)];
                    if (kind === 'note') b.text = rnd(2) ? 'Worked for ' + (id + 2) + 's' : 'Continued with Codex after Claude Code';
                    blocks.push(b); return b; };
                  const show = (changed, full) => omux.render({blocks: changed && {full: !!full, total: blocks.length, blocks: changed.map(b => JSON.parse(JSON.stringify(b)))},
                    session, name: 't', agentName, agent: 'claude', truncated: false, agents, git, status, going: status?.state === 'working'});
                  const look1 = () => [...list.children].filter(n => !n.classList.contains('status')).map(n => [n.dataset.id ?? 'foot',
                    [...n.classList].filter(c => !['enter', 'just-done', 'pinned'].includes(c)).sort().join('.'), n.dataset.sum || '',
                    n.querySelector(':scope > .turn-lead')?.textContent || '', n.querySelector(':scope > .turn-agents')?.textContent || '',
                    n.classList.contains('turn-foot') ? n.textContent : ''].join('|')).join('\\n');
                  make('user'); make('assistant'); make('user'); show(blocks, true);
                  for (let step = 0; step < 220; step++) {
                    let changed = [], what = rnd(14) % 13, shorter = false; if (what === 12) what = 7;
                    if (blocks.length > 20 && !rnd(20)) { what = 99; shorter = true; blocks.length -= 1 + rnd(4); }   // gone back to an earlier message
                    if (what < 5) changed = [make(['tools', 'assistant', 'thinking', 'tools', 'note'][what])];
                    else if (what === 5) changed = [make('user')];
                    else if (what === 6) { const t = blocks.filter(b => b.tools), b = t[rnd(t.length || 1)]; if (b) { b.rev++; const r = b.tools[rnd(2)]; r.isError = !r.isError; r.running = !r.isError && !rnd(3); changed = [b]; } }
                    else if (what === 7) { const t = blocks.filter(b => b.kind === 'user'), b = t[rnd(t.length)]; if (!agents.length || !rnd(4)) { b.agentIDs = b.agentIDs ? undefined : ['a1']; b.rev++; changed = [b]; }
                      agents = rnd(5) ? [{id: 'a1', description: 'looks ' + step, activity: 'reads', finished: !!rnd(2), blocked: false, codex: true}] : []; }
                    else if (what === 8) status = [null, {state: 'working', since: 1}, {state: 'done', workedFor: '9s'}, {state: 'blocked', detail: 'x'}][blocks.at(-1).kind === 'user' ? 1 : rnd(4)];   // right after a message the page holds Working for a moment
                    else if (what === 9) { const heads = list.querySelectorAll('.turn-head'); heads[rnd(heads.length)]?.click(); }
                    else if (what === 10) { const toggles = list.querySelectorAll('.step-toggle'); toggles[rnd(toggles.length || 1)]?.click(); }
                    else if (what === 11) { git = !git; if (!rnd(4)) agentName = agentName === 'Codex' ? 'Claude Code' : 'Codex'; }
                    show(changed.length || shorter ? changed : null);
                    const ids = [...list.querySelectorAll(':scope > [data-id]')].map(n => Number(n.dataset.id));
                    if (ids.length !== blocks.length || ids.some((id, k) => id !== k)) return 'step ' + step + ' (' + what + '): order ' + ids.join(' ');
                    const now = look1();
                    omux.setTheme({cards: false}); omux.setTheme(look);
                    const fresh = look1();
                    if (now !== fresh) { const a = now.split('\\n'), b = fresh.split('\\n'), i = a.findIndex((x, k) => x !== b[k]);
                      return 'step ' + step + ' (' + what + '): ' + a[i] + '  instead of  ' + b[i]; }
                  }
                  return 'same after ' + blocks.length + ' blocks, ' + list.querySelectorAll('.turn-head').length + ' turns' ;
                })()
                """)
            XCTAssertTrue(result.hasPrefix("same after"), "\(look): \(result)")
            XCTAssertGreaterThan(Int(result.split(separator: " ").dropLast().last ?? "") ?? 0, 10, "enough turns to leave alone: \(result)")
        }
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
        // Smaller, as large as it was, and smaller again: the page took its own way up for the reader's.
        for (step, height) in [580.0, 440, 300, 600, 430, 600, 520].enumerated() {
            try await resize(height)
            // The page is told of its size with its next frame, which a busy Mac takes a while for.
            var left = await fromEnd()
            for _ in 0..<150 where abs(left) > 1 { try await Task.sleep(for: .milliseconds(20)); left = await fromEnd() }
            XCTAssertEqual(left, 0, accuracy: 1, "step \(step), at \(height)")
        }
    }

    /// A conversation in a window, so the page gets frames and scrolls as it does in the app.
    private func scrollingPage() async throws -> (Page, NSWindow) {
        let page = try await loadPage()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(page.view)
        let set = await page.run("""
            omux.setTheme({cards:true,chat:true,readingMode:'review'});
            window.words='A line of the reply that is there to be read. '.repeat(40);
            window.T={};
            // A window that isn't on the screen gets no frames.
            window.requestAnimationFrame=f=>setTimeout(f,16);
            const to=window.scrollTo.bind(window); window.scrollTo=(a,b)=>typeof a==='object' ? to(0,a.top) : to(a,b);
            window.draw=(s,n,extra={})=>{ T[s]=Array.from({length:n},(_,id)=>({id,rev:0,kind:id%2?'assistant':'user',text:(id%2?words:'Question ')+id})); omux.render({session:s,agentName:'Claude Code',blocks:{full:true,total:n,blocks:T[s]},...extra}); };
            window.more=(s,add,extra={})=>{ for (const b of add) T[s][b.id]=b; omux.render({session:s,agentName:'Claude Code',blocks:{full:false,total:T[s].length,blocks:add},...extra}); };
            window.left=()=>Math.round(document.scrollingElement.scrollHeight-innerHeight-scrollY);
            window.top_=id=>Math.round(document.querySelector('[data-id="'+id+'"]').getBoundingClientRect().top);
            'ok'
            """)
        XCTAssertEqual(set, "ok")
        return (page, window)
    }

    /// Going up a little while the agent writes was undone by its next words, within 120 points
    /// of the end.
    func testGoingUpALittleHoldsThePageWhileTheAgentWrites() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        let working = "{status:{state:'working'},going:true}"
        _ = await page.run("draw('a',8,\(working)); 'ok'")
        try await Task.sleep(for: .milliseconds(100))
        var left = await page.run("String(left())")
        XCTAssertEqual(left, "0")
        _ = await page.run("window.dispatchEvent(new WheelEvent('wheel',{deltaY:-40})); scrollBy(0,-40); 'ok'")
        try await Task.sleep(for: .milliseconds(250))
        let was = await page.run("String(top_(7))")
        _ = await page.run("more('a',[{id:7,rev:1,kind:'assistant',text:words+words+7}],\(working)); 'ok'")
        try await Task.sleep(for: .milliseconds(800))
        let now = await page.run("String(top_(7))")
        XCTAssertEqual(now, was, "the page stays where it is read")
        // Back at the end it follows again, also when more comes before the page is told of the scroll.
        _ = await page.run("scrollTo(0,document.body.scrollHeight); more('a',[{id:7,rev:2,kind:'assistant',text:words+words+words+7}],\(working)); 'ok'")
        try await waitUntil("not followed") { await page.run("String(left())") == "0" }
        // The wheel is told before the page has moved: what comes in between doesn't take it along.
        try await Task.sleep(for: .milliseconds(700))
        _ = await page.run("window.dispatchEvent(new WheelEvent('wheel',{deltaY:-40})); window.was=scrollY; more('a',[{id:7,rev:3,kind:'assistant',text:words.repeat(4)+7}],\(working)); 'ok'")
        try await Task.sleep(for: .milliseconds(100))
        let kept = await page.run("String(scrollY-was)+' '+String(left()>100)")
        XCTAssertEqual(kept, "0 true")
        // A message that is sent is shown, wherever the page was.
        _ = await page.run("window.dispatchEvent(new WheelEvent('wheel',{deltaY:-300})); scrollBy(0,-300); 'ok'")
        try await Task.sleep(for: .milliseconds(250))
        _ = await page.run("more('a',[{id:8,rev:0,kind:'user',text:'Next',pending:'sent'}],{status:null}); 'ok'")
        try await Task.sleep(for: .milliseconds(900))
        left = await page.run("String(left())")
        XCTAssertEqual(left, "0")
    }

    /// The search went back to its first hit with every word the agent wrote.
    func testTheSearchStaysAtItsHitWhileTheAgentWrites() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        _ = await page.run("""
            window.input=document.querySelector('.find input');
            window.search=q=>{ input.value=q; input.dispatchEvent(new Event('input')); };
            window.step=back=>input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',shiftKey:back,bubbles:true}));
            window.at=()=>{ const hit=document.querySelector('mark.current'); return [document.querySelector('.find .count').textContent, hit?.closest('[data-id]')?.dataset.id ?? 'live', Math.round(hit?.getBoundingClientRect().top)].join(', '); };
            window.busy=live=>({status:{state:'working',live},going:true});
            draw('a',8,busy()); omux.find(); search('to be read'); 'ok'
            """)
        try await Task.sleep(for: .milliseconds(100))
        // In the reply being written, at the end of the page.
        let hit = await page.run("step(true); step(true); at()")
        XCTAssertTrue(hit.hasPrefix("159 of 160, 7, "), hit)
        for piece in 1...4 {
            _ = await page.run("more('a',[{id:7,rev:\(piece),kind:'assistant',text:words+7+(' And more to be read. '.repeat(20)+'\\n\\n').repeat(\(piece))}],busy()); 'ok'")
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(700))
        var now = await page.run("at()")
        XCTAssertEqual(now, hit.replacingOccurrences(of: "of 160", with: "of 240"), "the hit and the page stay")
        // In a reply read off the screen, whose record then takes its place.
        _ = await page.run("omux.render({session:'a',agentName:'Claude Code',blocks:null,...busy('First to be read.\\n\\nLast to be read.')}); search('to be read'); step(true); 'ok'")
        try await Task.sleep(for: .milliseconds(100))
        now = await page.run("at()")
        XCTAssertTrue(now.hasPrefix("242 of 242, live, "), now)
        now = await page.run("more('a',[{id:8,rev:0,kind:'assistant',text:'First to be read.\\n\\nLast to be read. All to be read.'}],busy()); at()")
        XCTAssertTrue(now.hasPrefix("242 of 243, 8, "), now)
        // Typing still goes to the first hit, and with the search closed the end is followed again.
        now = await page.run("search('question'); at()")
        XCTAssertTrue(now.hasPrefix("1 of 4, 0, "), now)
        _ = await page.run("scrollTo(0,document.body.scrollHeight); document.querySelector('[data-close]').click(); 'ok'")
        try await Task.sleep(for: .milliseconds(100))
        _ = await page.run("more('a',[{id:8,rev:1,kind:'assistant',text:words+words}],busy()); 'ok'")
        try await Task.sleep(for: .milliseconds(900))
        let left = await page.run("String(left())")
        XCTAssertEqual(left, "0")
    }

    /// A session just opened is put in its place a second time once it is drawn. On a busy Mac a
    /// search, a scroll or a key came in between, and the page went back to its end.
    func testWhatIsDoneWhileASessionOpensStays() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        for act in ["omux.find(); document.querySelector('.find input').value='question'; document.querySelector('.find input').dispatchEvent(new Event('input'));",
                    "dispatchEvent(new WheelEvent('wheel',{deltaY:-900})); scrollBy(0,-900);",
                    "dispatchEvent(new KeyboardEvent('keydown',{key:'Home'})); scrollTo(0,0);"] {
            _ = await page.run("document.querySelector('[data-close]').click(); draw('b',2); 'ok'")
            try await Task.sleep(for: .milliseconds(60))
            let there = await page.run("draw('a',30,{status:{state:'working'},going:true}); \(act) window.was=scrollY; String(left()>800)")
            XCTAssertEqual(there, "true", act)
            try await Task.sleep(for: .milliseconds(100))
            // Nor does the agent's next word take the page along.
            _ = await page.run("more('a',[{id:29,rev:1,kind:'assistant',text:words+words}],{status:{state:'working'},going:true}); 'ok'")
            try await Task.sleep(for: .milliseconds(200))
            let moved = await page.run("String(scrollY-was)")
            XCTAssertEqual(moved, "0", act)
            _ = await page.run("scrollTo(0,document.body.scrollHeight); 'ok'")
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    /// With the search left open, another session said "1 of 15" without showing that one, and
    /// Return went on to the second.
    func testASearchBeginsAtTheFirstHitOfASessionJustShown() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        _ = await page.run("""
            window.input=document.querySelector('.find input');
            window.step=back=>input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',shiftKey:back,bubbles:true}));
            window.at=()=>{ const hit=document.querySelector('mark.current'), box=hit?.getBoundingClientRect(); return [document.querySelector('.find .count').textContent, hit?.closest('[data-id]').dataset.id, box?.height>0 && box.top>=0 && box.bottom<=innerHeight].join(); };
            draw('b',30); draw('a',30); omux.find(); input.value='question'; input.dispatchEvent(new Event('input')); 'ok'
            """)
        for (session, back, first) in [("b", "false", "1 of 15,0,true"), ("a", "true", "15 of 15,28,true")] {
            _ = await page.run("draw('\(session)',30); window.was=scrollY; 'ok'")
            try await Task.sleep(for: .milliseconds(100))
            // What the agent writes there meanwhile changes nothing about it.
            let shown = await page.run("more('\(session)',[{id:29,rev:1,kind:'assistant',text:words+29}]); at()+' '+(scrollY===was)")
            XCTAssertEqual(shown, "15 matches,,false true", session)
            let gone = await page.run("step(\(back)); at()")
            XCTAssertEqual(gone, first, session)
        }
    }

    /// The buttons and details around a reply counted as hits, though nobody can see them there.
    func testTheSearchCountsWhatWasSaidAndComesBackWithItsCount() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true,readingMode:'review'}", "{cards:true,readingMode:'review'}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme(\(look));
                  const blocks=[{id:0,kind:'user',text:'Agent, one',time:1,rev:0},{id:1,kind:'thinking',text:'So',rev:0},
                    {id:2,kind:'tools',rev:0,tools:Array.from({length:9},(_,i)=>({id:'t'+i,name:'Bash',detail:'step '+i,result:'ok',running:false}))},
                    {id:3,kind:'assistant',text:'Two\\n\\n```\\nthree\\n```',rev:0,model:'claude-opus-5-6',tokensOut:9},{id:4,kind:'note',text:'Worked for 9s',rev:0}];
                  omux.render({session:JSON.stringify(\(look)),agentName:'Claude Code',agent:'claude',summary:{turns:1,branch:'main'},status:{state:'done',workedFor:'9s'},blocks:{full:true,total:5,blocks}});
                  const input=document.querySelector('.find input'), count=()=>document.querySelector('.find .count').textContent;
                  const find=q=>{ input.value=q; input.dispatchEvent(new Event('input')); return count(); };
                  omux.find();
                  const none=['copy','save to','opus','thinking','earlier','claude','main','done',...(document.querySelector('.turn-worked') ? ['worked'] : [])].filter(q=>find(q)!=='No matches');
                  if (none.length) return 'counted: '+none;
                  if (find('t')!=='1 of 6') return 'text '+count();
                  input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));
                  document.querySelector('[data-close]').click();
                  if (count() || document.querySelector('mark')) return 'closed';
                  omux.find();
                  if (count()!=='2 of 6' || !document.querySelector('mark.current')) return 'again: '+count();
                  // A step that is opened is drawn again: what was found in it is still marked.
                  input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));
                  document.querySelector('.fold').click();
                  return count()==='3 of 12' && [...document.querySelectorAll('mark.current')].length===1 ? 'ok' : 'redrawn: '+count();
                })()
                """)
            XCTAssertEqual(result, "ok", look)
        }
    }

    /// "Open" and "Changes" stand at every edited file, and a finished agent says "done".
    func testTheSearchLeavesOutTheButtonsOfAStep() async throws {
        let page = try await loadPage()
        for look in ["{cards:true,chat:true,readingMode:'review'}", "{cards:true,readingMode:'review'}", "{cards:false}"] {
            let result = await page.run("""
                (() => {
                  omux.setTheme(\(look));
                  const edit=id=>({id,name:'Edit',detail:'src/'+id,path:'/src/'+id,old:'a',new:'b',result:'ok',running:false});
                  const tools=[edit('e'),{id:'o',name:'Bash',detail:'npm test',output:'x'.repeat(6000),result:'ok',running:false},{id:'t',name:'Task',agent:'ag',detail:'Look around',result:'ok',running:false}];
                  omux.render({session:JSON.stringify(\(look)),status:null,going:false,git:true,agents:[{id:'ag',description:'Look around',activity:'Reading',elapsed:'3s',finished:true,blocked:false,fresh:false}],
                    blocks:{full:true,total:4,blocks:[{id:0,kind:'user',text:'Go',rev:0},{id:1,kind:'tools',rev:0,tools},{id:2,kind:'tools',rev:0,claude:true,tools:[edit('f')]},{id:3,kind:'assistant',text:'So',rev:0}]}});
                  document.querySelector('.step-toggle')?.click();
                  document.querySelector('[data-row=o]').click();
                  const said=[...document.querySelectorAll('.changes, .more-output, .tool [data-agent]')].map(n=>n.textContent).join(' ');
                  const input=document.querySelector('.find input');
                  omux.find();
                  return said+' | '+['open','changes','show all','done','src/','npm','look around'].map(q=>{ input.value=q; input.dispatchEvent(new Event('input')); return document.querySelector('.find .count').textContent; }).join(', ');
                })()
                """)
            XCTAssertEqual(result, "Open ↗ … 1,500 characters hidden · show all done · 3s ↗ Changes ↗ | No matches, No matches, No matches, No matches, 1 of 2, 1 of 1, 1 of 1", look)
        }
    }

    /// Left further up, and with more in it since, it opened where it had been left: in the middle,
    /// with the news out of sight below.
    func testASessionOpensAtItsNewestWords() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        func end(_ when: String, line: UInt = #line) async throws {
            for wait in [0, 100, 700] {
                try await Task.sleep(for: .milliseconds(wait))
                let left = await page.run("String(left())")
                XCTAssertEqual(left, "0", "\(when), after \(wait) ms", line: line)
            }
        }
        _ = await page.run("omux.setTheme({cards:true,chat:false,readingMode:'review'}); draw('a',300); 'ok'")
        try await end("the first time, also once the older messages are drawn above")
        for (more, going) in [(302, false), (302, false), (310, true)] {
            for _ in 0..<60 where await page.run("String(!!document.querySelector('[data-id=\"0\"]'))") != "true" { try await Task.sleep(for: .milliseconds(50)) }
            let away = await page.run("window.dispatchEvent(new WheelEvent('wheel',{deltaY:-40})); scrollTo(0,400); String(left() > 1000)")
            XCTAssertEqual(away, "true")
            try await Task.sleep(for: .milliseconds(200))
            _ = await page.run("draw('b',4); 'ok'")
            try await end("another one")
            _ = await page.run("draw('a',\(more),{status:{state:'\(going ? "working" : "done")'},going:\(going)}); 'ok'")
            try await end("back in it")
        }
    }

    /// A phone gets the newest part first, and keeps the chats it showed last. Back in one, it is
    /// there at its end before the Mac has said anything, and takes what is new.
    func testAPhoneKeepsItsChats() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        let made = await page.run("""
            window.all=n=>Array.from({length:n},(_,id)=>({id,rev:0,kind:id%2?'assistant':'user',text:(id%2?words:'Question ')+id}));
            window.say=(s,v,blocks,extra={})=>omux.render({session:s,agentName:'Claude Code',stamp:{run:'r',version:v},blocks,...extra});
            window.ids=()=>Array.from(document.querySelectorAll('[data-id]'),e=>+e.dataset.id);
            say('a',7,{full:true,total:200,from:140,blocks:all(200).slice(140)});
            [JSON.stringify(omux.has('a')), left(), ids()[0], ids().at(-1)].join(' ')
            """)
        XCTAssertEqual(made, "null 0 140 199", "half of a chat isn't one to come back to")
        _ = await page.run("say('a',7,{full:false,total:200,blocks:all(200).slice(0,140)}); 'ok'")
        for _ in 0..<60 where await page.run("String(ids()[0])") != "0" { try await Task.sleep(for: .milliseconds(50)) }
        let whole = await page.run("[ids().every((id,i)=>id===i), ids().length, left(), JSON.stringify(omux.has('a'))].join(' ')")
        XCTAssertEqual(whole, #"true 200 0 {"run":"r","version":7,"pictures":[]}"#)
        let back = await page.run("""
            say('b',1,{full:true,total:4,blocks:all(4)});
            const other=ids().length, at=omux.reopen('a');
            const there=[other, at.version, ids().at(-1), left()];
            say('a',8,{full:false,total:202,blocks:[{id:200,rev:0,kind:'user',text:'And now?'},{id:201,rev:0,kind:'assistant',text:'Done.'}]});
            [...there, ids().at(-1), left(), omux.has('a').version, omux.has('b').version, omux.reopen('c')].join(' ')
            """)
        XCTAssertEqual(back, "4 7 199 0 201 0 8 1 ")
        // The same one again: at its end, wherever it was being read.
        _ = await page.run("scrollTo(0,0); 'ok'")
        try await Task.sleep(for: .milliseconds(100))
        let again = await page.run("const was=left(); omux.reopen('a'); [was>500, left(), ids().at(-1)].join(' ')")
        XCTAssertEqual(again, "true 0 201")
        // As many as fit, and none on a Mac, which has them itself.
        let few = await page.run("""
            for (let i=0;i<9;i++) say('s'+i,1,{full:true,total:4,blocks:all(4)});
            const kept=['a','b',...Array.from({length:9},(_,i)=>'s'+i)].filter(s=>omux.has(s)).join(' ');
            draw('m',4); draw('n',4);
            [kept, omux.has('m'), omux.has('n'), omux.reopen('m')].join(',')
            """)
        XCTAssertEqual(few, "s0 s1 s2 s3 s4 s5 s6 s7 s8,,,")
    }

    func testAPictureComesAfterItsWords() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        let first = await page.run("""
            window.dot='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
            window.N='picture:0123456789abcdef'; window.M='picture:fedcba9876543210';
            window.asks=(rev,...images)=>({id:0,rev,kind:'user',text:'Look',images});
            window.did=(rev,...images)=>({id:1,rev,kind:'tools',tools:[{id:'t',name:'Read',detail:'a.png',result:'Done',images}]});
            window.now=()=>[...document.querySelectorAll('.thumb')].map(i=>(i.dataset.picture||'-')+' '+(i.getAttribute('src')===dot)).join(',')+' | '+document.querySelectorAll('.shot').length+' '+!!document.querySelector('.shot img[src]');
            omux.render({session:'a',stamp:{run:'r',version:1},blocks:{full:true,total:3,blocks:[asks(0,N,M,'picture:x" onerror="1'),did(0,N),{id:2,rev:0,kind:'assistant',text:words+words+words}]}});
            now()+' '+left()
            """)
        XCTAssertEqual(first, "picture:0123456789abcdef false,picture:fedcba9876543210 false | 1 false 0", "what isn't a name isn't drawn")
        _ = await page.run("omux.render({session:'a',pictures:{[N]:dot,[M]:'https://example.com/a.png'}}); omux.render({session:'b',pictures:{[M]:dot}}); 'ok'")
        for _ in 0..<60 where await page.run("String(!!document.querySelector('.shot img[src]'))") != "true" { try await Task.sleep(for: .milliseconds(30)) }
        let then = await page.run("now()+' '+left()+' '+JSON.stringify(omux.has('a').pictures)")
        XCTAssertEqual(then, #"- true,picture:fedcba9876543210 false | 1 true 0 ["picture:0123456789abcdef"]"#)
        // It is known by its name from then on.
        let later = await page.run("omux.render({session:'a',stamp:{run:'r',version:2},blocks:{full:false,total:3,blocks:[asks(1,N)]}}); now()")
        XCTAssertEqual(later, "- true | 1 true")
    }

    /// The end of a turn drew the reply again from nothing, a blink before its record took over.
    func testTheReplyStaysOnThePageAsItsTurnEnds() async throws {
        let (page, window) = try await scrollingPage()
        defer { window.close() }
        let result = await page.run("""
            (() => {
              draw('a',3,{status:{state:'working',live:words},going:true});
              document.getAnimations().forEach(a=>{ try { a.finish(); } catch {} });
              const live=document.querySelector('.live'), at=live.getBoundingClientRect().top;
              omux.render({session:'a',agentName:'Claude Code',status:{state:'done',live:words,workedFor:'9s'},going:false});
              const now=document.querySelector('.live');
              if (now!==live) return 'drawn again';
              if (document.querySelectorAll('.status').length!==1 || !document.querySelector('.status').classList.contains('done')) return 'status ' + document.querySelector('.status').className;
              if (document.querySelector('.status').getAnimations().length) return 'fades in';
              const moved=now.getBoundingClientRect().top-at;
              if (Math.abs(moved)>=2) return 'moved '+moved;
              // Its record, and with it the end of the status line.
              more('a',[{id:3,rev:0,kind:'assistant',text:words}],{status:{state:'done',workedFor:'9s'},going:false});
              const after=document.querySelector('[data-id="3"] p').getBoundingClientRect().top-at;
              return Math.abs(after)<2 ? 'still' : 'moved '+after+' with its record';
            })()
            """)
        XCTAssertEqual(result, "still")
    }
}
