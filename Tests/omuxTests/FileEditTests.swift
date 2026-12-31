import XCTest
@testable import OmuxCore

/// Taking an agent's changes back from files that others may have changed since.
final class FileEditTests: XCTestCase {
    private func plan(_ edits: [FileEdit], _ files: [String: String]) -> [String: FileReturn] {
        Dictionary(uniqueKeysWithValues: FileReturn.plan(edits) { files[$0].map { Data($0.utf8) } }.map { ($0.path, $0) })
    }
    private func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }

    /// What Claude Code records of an edit. `whole`: files under about 10 KB come with their earlier text.
    private func edit(_ before: String, _ old: String, _ new: String, path: String = "/a", all: Bool = false, whole: Bool = true) -> (FileEdit, String) {
        let after = all ? before.replacingOccurrences(of: old, with: new) : before.replacingCharacters(in: before.range(of: old)!, with: new)
        var result: [String: Any] = ["filePath": path, "oldString": old, "newString": new, "replaceAll": all, "userModified": false,
                                     "structuredPatch": Self.patch(before, after)]
        result["originalFile"] = whole ? before : NSNull()
        return (FileEdit.claude(["type": "user", "toolUseResult": result])!, after)
    }

    /// A patch as Claude Code writes it, tabs at the start of a line as two spaces.
    private static func patch(_ before: String, _ after: String) -> [[String: Any]] {
        FileEdit.passages(from: Array(before.utf8), to: Array(after.utf8)).map { passage in
            func shown(_ mark: String, _ lines: [FileEdit.Line]) -> [String] {
                lines.map { mark + String(decoding: FileEdit.spaced($0), as: UTF8.self) }
            }
            var trail = passage.trail
            if trail.last == [] { trail.removeLast() }
            return ["oldStart": 1, "newStart": passage.line - passage.lead.count + 1,
                    "lines": shown(" ", passage.lead) + shown("-", passage.old) + shown("+", passage.new) + shown(" ", trail)]
        }
    }

    func testChangesComeBackInTurn() {
        let start = "one\ntwo\nthree\nfour\n"
        let (first, a) = edit(start, "two", "zwei"), (second, b) = edit(a, "zwei\nthree", "2\n2b\n3")
        let back = plan([first, second], ["/a": b])["/a"]
        XCTAssertEqual(text(back?.then), start)
        XCTAssertEqual([back?.stays, back?.added, back?.removed], [0, 3, 2])
        XCTAssertEqual(plan([first, second], ["/a": start]), [:], "Nothing to do where it has been taken back already")
    }

    func testWhatOthersChangedStays() {
        let start = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        for whole in [true, false] {
            let (first, a) = edit(start, "line 5", "LINE 5", whole: whole), (second, b) = edit(a, "line 20\n", "", whole: whole)
            let now = "top\n" + b.replacingOccurrences(of: "line 28", with: "line 28, by hand")
            let back = plan([first, second], ["/a": now])["/a"]
            XCTAssertEqual(text(back?.then), "top\n" + start.replacingOccurrences(of: "line 28", with: "line 28, by hand"), "whole: \(whole)")
            XCTAssertEqual(back?.stays, 0)

            // The same line, changed by hand since: that one stays, the other goes.
            let own = b.replacingOccurrences(of: "LINE 5", with: "my line 5")
            let part = plan([first, second], ["/a": own])["/a"]
            XCTAssertEqual(text(part?.then), start.replacingOccurrences(of: "line 5\n", with: "my line 5\n"), "whole: \(whole)")
            XCTAssertEqual(part?.stays, 1)
        }
    }

    func testTabsAndPiecesOfALineInLongFiles() {
        let start = (0..<40).map { "func f\($0)() {\n\tif a {\n\t\tcall(\($0), a)\n\t}\n}\n" }.joined()
        func check(_ old: String, _ new: String, all: Bool = false, _ line: UInt = #line) {
            let (change, after) = edit(start, old, new, all: all, whole: false)
            guard case .piece = change.change else { return XCTFail("not a piece", line: line) }
            let back = plan([change], ["/a": after])["/a"]
            XCTAssertEqual(text(back?.then), start, line: line)
            XCTAssertEqual(back?.stays, 0, line: line)
            // With lines above it that came later.
            let moved = plan([change], ["/a": "// new\n\n" + after])["/a"]
            XCTAssertEqual(text(moved?.then), "// new\n\n" + start, line: line)
        }
        check("call(7, a)", "call(7)")
        check("(7, a)", "(7, b)")
        // Only taken out: there is nothing of the new text to look for.
        check(", a)\n\t}\n}\nfunc f8", ")\n\t}\n}\nfunc f8")
        check("\t\tcall(9, a)\n", "")
        check("\n\t\tcall(9, a)", "")
        check("call(9, ", "")
        // The same words stand in many places.
        check("\tif a {\n\t\tcall(12, a)\n\t}", "\tcall(12, a)")
        check("\t\tcall(12, a)\n\t}\n", "\t\tcall(12, a)\n\t}\n\t}\n")
        check("if a {", "if b {", all: true)
    }

    func testWhatAFormatterMadeOfIt() {
        let start = "import a\n\nfunction one() {\n  return 1;\n}\n\nfunction two(a, b) {\n  return a;\n}\n" + String(repeating: "// more\n", count: 20)
        for whole in [true, false] {
            let (first, a) = edit(start, "  return a;", "  return sum({a: a, b: b, more: 'x'})", whole: whole)
            let formatted = a.replacingOccurrences(of: "  return sum({a: a, b: b, more: 'x'})", with: "  return sum({\n    a: a,\n    b: b,\n    more: \"x\",\n  });")
            let (second, b) = edit(formatted, "return 1;", "return 2", whole: whole)
            let back = plan([first, second], ["/a": b.replacingOccurrences(of: "return 2", with: "return 2;")])["/a"]
            XCTAssertEqual(text(back?.then), start, "whole: \(whole)")
            XCTAssertEqual(back?.stays, 0)
        }
    }

    func testAFileThatGitPutBack() {
        let start = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let (first, a) = edit(start, "line 5\n", "zwei\n", whole: false), (second, _) = edit(a, "zwei\nline 6", "2\n2b\n6", whole: false)
        XCTAssertEqual(plan([first, second], ["/a": start + "mine\n"]), [:], "Nothing of the agent's is in it")
    }

    func testAllPlacesOfAWordButTheOnesFromBefore() {
        let start = "let a = 1\nlet b = 2\nprint(a)\n" + String(repeating: "//\n", count: 20) + "use(a, count)\n"
        let (change, after) = edit(start, "(a", "(count", all: true, whole: false)
        XCTAssertEqual(text(plan([change], ["/a": after])["/a"]?.then), start)
    }

    func testFilesThatCameAndWent() {
        let made = FileEdit.claude(["toolUseResult": ["type": "create", "filePath": "/new", "content": "x\n", "structuredPatch": [], "originalFile": NSNull()]])!
        let (later, after) = edit("x\n", "x", "y", path: "/new")
        let gone = plan([made, later], ["/new": after])["/new"]
        XCTAssertEqual([gone?.changes, gone?.then == nil], [true, true])
        XCTAssertEqual([gone?.added, gone?.removed], [1, 0])
        XCTAssertEqual(plan([made, later], [:]), [:], "Removed since")
        let kept = plan([made, later], ["/new": after + "mine\n"])["/new"]
        XCTAssertEqual([kept?.changes == true, kept?.stays == 1], [false, true], "A file someone else wrote in isn't removed")

        let deleted = FileEdit.codex(["path": "/old", "kind": ["type": "delete"], "diff": "was here\n"])!
        XCTAssertEqual(text(plan([deleted], [:])["/old"]?.then), "was here\n")
        XCTAssertEqual(plan([deleted], ["/old": "another\n"])["/old"]?.changes, false)
    }

    func testAFileWrittenAnew() {
        func write(_ before: String, _ after: String, whole: Bool) -> FileEdit {
            FileEdit.claude(["toolUseResult": ["type": "update", "filePath": "/a", "content": after, "structuredPatch": Self.patch(before, after),
                                               "originalFile": whole ? before : NSNull()] as [String: Any]])!
        }
        let tabs = "a {\n\tone\n\ttwo\n}\n", mixed = "a {\n\tone\n  two\n}\n"
        for (before, after, whole) in [(tabs, "a {\n\tone\n\t2\n}\n", true), (tabs, "a {\n\tone\n\t2\n}\n", false), ("a\nb\n", "a\nc", true)] {
            XCTAssertEqual(text(plan([write(before, after, whole: whole)], ["/a": after])["/a"]?.then), before)
        }
        // Whether a line began with tabs or spaces isn't on record: better left than wrong.
        let unsure = plan([write(mixed, mixed.replacingOccurrences(of: "one", with: "1"), whole: false)], ["/a": mixed.replacingOccurrences(of: "one", with: "1")])["/a"]
        XCTAssertEqual([unsure?.changes == true, unsure?.stays == 1], [false, true])
    }

    func testWindowsLineEnds() {
        let (change, _) = edit("one\ntwo\nthree\n", "two", "zwei\n2")
        XCTAssertEqual(text(plan([change], ["/a": "one\r\nzwei\r\n2\r\nthree\r\n"])["/a"]?.then), "one\r\ntwo\r\nthree\r\n")
    }

    func testNotebooks() {
        let edit = FileEdit.claude(["toolUseResult": ["notebook_path": "/n.ipynb", "original_file": "{1}", "updated_file": "{2}", "new_source": "2"]])!
        XCTAssertEqual(text(plan([edit], ["/n.ipynb": "{2}"])["/n.ipynb"]?.then), "{1}")
        XCTAssertNil(FileEdit.claude(["toolUseResult": ["stdout": "", "stderr": ""]]))
        XCTAssertNil(FileEdit.claude(["toolUseResult": "Error: no such file"]))
    }

    func testCodexDiffs() {
        let before = "a\nb\nc\nd\ne\nf\ng\nh\ni\n", after = "a\nB\nc\nd\ne\nf\ng\nh\nh2\ni"
        let diff = "@@ -1,9 +1,10 @@\n a\n-b\n+B\n c\n d\n e\n f\n g\n h\n-i\n+h2\n+i\n\\ No newline at end of file\n"
        let change = FileEdit.codex(["path": "/a", "kind": ["type": "update", "move_path": NSNull()], "diff": diff])!
        XCTAssertEqual(text(plan([change], ["/a": after])["/a"]?.then), before)
        XCTAssertEqual(text(plan([change], ["/a": "0\n" + after])["/a"]?.then), "0\n" + before)

        let moved = FileEdit.codex(["path": "/a", "kind": ["type": "update", "move_path": "/b"], "diff": "@@ -1 +1 @@\n-x\n+y\n\n\nMoved to: /b"])!
        let back = plan([moved], ["/b": "y\n"])
        XCTAssertEqual(text(back["/a"]?.then), "x\n")
        XCTAssertEqual(back["/b"]?.then == nil && back["/b"]?.now != nil, true)
        let inserted = FileEdit.codex(["path": "/a", "kind": ["type": "update"], "diff": "@@ -2,0 +3,1 @@\n+new\n"])!
        XCTAssertEqual(text(plan([inserted], ["/a": "1\n2\nnew\n3\n"])["/a"]?.then), "1\n2\n3\n")
    }

    /// Random edits on random files, with somebody else's lines in between: all of the agent's go,
    /// all of theirs stay.
    func testManyEditsAndSomebodyElses() {
        var random = SystemRandomNumberGenerator()
        for round in 0..<120 {
            let whole = round % 2 == 0
            var lines = (0..<60).map { "\(String(repeating: "\t", count: $0 % 3))line \($0) \(UUID().uuidString.prefix(4))" }
            let start = lines
            var now = lines.joined(separator: "\n") + "\n", edits: [FileEdit] = [], own: [Int: String] = [:]
            // The agent works in the first 40 lines, the other in the rest.
            for _ in 0..<6 {
                let at = Int.random(in: 0..<40, using: &random), old = lines[at]
                guard old.contains("line"), now.components(separatedBy: old).count == 2 else { continue }
                let new = ["\(old) and more", "x\(at)", "\(old)\n\tnew after \(at)", String(old.dropLast(3))][Int.random(in: 0..<4, using: &random)]
                let (change, after) = edit(now, old, new, whole: whole)
                edits.append(change); now = after
                lines[at] = "gone \(at)"
                let mine = Int.random(in: 42..<60, using: &random)
                now = now.replacingOccurrences(of: start[mine] + "\n", with: "mine \(mine) \(round)\n")
                own[mine] = own[mine] ?? "mine \(mine) \(round)"
            }
            var expected = start
            for (at, text) in own { expected[at] = text }
            let back = plan(edits, ["/a": now])["/a"]
            XCTAssertEqual(text(back?.then ?? Data(now.utf8)), expected.joined(separator: "\n") + "\n", "round \(round)")
            XCTAssertEqual(back?.stays ?? 0, 0)
        }
    }
}
