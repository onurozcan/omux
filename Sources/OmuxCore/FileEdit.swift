import Foundation

/// One change an agent made to a file, by its own record, and the way back from it.
///
/// Going back never puts an old copy of a file in place of today's: what someone else changed
/// since would be gone. It looks for what the agent put there, and puts back what was there before.
public struct FileEdit: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// All of the file, before and after. Nil where there was none.
        case whole(before: [UInt8]?, after: [UInt8]?)
        /// Runs of lines, as they are in the file.
        case passages([Passage])
        /// One piece of text put in place of another. The agent shows the lines around it with every
        /// tab at their start as two spaces, so they only tell where it was.
        case piece(old: [UInt8], new: [UInt8], everywhere: Bool, around: [Passage])
        /// Its record doesn't say enough.
        case unknown
    }

    /// Lines that changed, with unchanged ones before and after them.
    public struct Passage: Equatable, Sendable {
        /// Where `new` starts in the file after the change, counted from 0.
        public var line: Int
        public var lead: [Line], old: [Line], new: [Line], trail: [Line]
    }

    public typealias Line = [UInt8]

    public var path: String
    /// Where the file was, when the change moved it.
    public var from: String?
    public var change: Change

    public init(path: String, from: String? = nil, change: Change) { self.path = path; self.from = from; self.change = change }

    // MARK: Taking it back

    /// What came of taking a change back: how many of its places stay, because what the agent put
    /// there isn't there any more, and whether the file was as before it already.
    struct Outcome { var stays = 0, wasBack = false }

    func undo(in text: inout [UInt8]?) -> Outcome {
        switch change {
        case .unknown: return Outcome(stays: 1)
        case .whole(let before, let after):
            if text == before { return Outcome(wasBack: true) }
            if text == after { text = before; return Outcome() }
            guard let before, let after, let now = text else { return Outcome(stays: 1) }
            return Self.undo(Self.passages(from: before, to: after), in: now, into: &text)
        case .passages(let passages):
            guard let now = text else { return Outcome(stays: 1) }
            return Self.undo(passages, in: now, into: &text)
        case .piece(let old, let new, let everywhere, let around):
            guard let now = text else { return Outcome(stays: 1) }
            var changed = now
            if Self.replace(new, by: old, everywhere: everywhere, around: around, in: &changed) { text = changed; return Outcome() }
            // Not to be found as it was written. The lines the agent showed may tell more.
            var lines = Self.lines(of: now), outcome = Outcome(stays: 1)
            if !around.isEmpty, let around = Self.tabbed(around, in: lines) { outcome = Self.undo(around, in: &lines) }
            if outcome.stays == 0 { text = Self.text(of: lines); return outcome }
            // Someone changed another part of the line.
            changed = now
            if !everywhere, Self.replace(new, by: old, everywhere: false, around: around, inLinesAsWritten: false, in: &changed) { text = changed; return Outcome() }
            return Outcome(stays: 1)
        }
    }

    private static func undo(_ passages: [Passage], in now: [UInt8], into text: inout [UInt8]?) -> Outcome {
        var lines = Self.lines(of: now)
        let outcome = undo(passages, in: &lines)
        text = Self.text(of: lines)
        return outcome
    }

    private static func undo(_ passages: [Passage], in lines: inout [Line]) -> Outcome {
        let start = lines
        var outcome = Outcome()
        // From the end, so the numbers of the ones above still hold.
        for passage in passages.reversed() where !undo(passage, in: &lines) { outcome.stays += 1 }
        outcome.wasBack = outcome.stays == 0 && lines == start
        return outcome
    }

    private static func undo(_ passage: Passage, in lines: inout [Line]) -> Bool {
        // With all the lines around it, then with fewer: someone may have changed one of those.
        // With one or none only where the text has no second place like it.
        for around in stride(from: 3, through: 0, by: -1) {
            let lead = Array(passage.lead.suffix(around)), trail = Array(passage.trail.prefix(around))
            if around > 0, lead.count < around, trail.count < around { continue }
            func find(_ side: [Line]) -> Int? {
                guard around > 0 || side.contains(where: { !isBlank($0) }) else { return nil }
                return place(of: lead + side + trail, near: passage.line - lead.count, in: lines, alone: around < 2)
            }
            if let at = find(passage.new) {
                lines.replaceSubrange(at + lead.count..<at + lead.count + passage.new.count, with: passage.old)
                return true
            }
            // Taken back already, by the user or by the agent.
            if find(passage.old) != nil { return true }
        }
        // A formatter may have been over it: the same but for spaces, line ends, quotes and commas.
        if let range = loosely(passage.new, of: passage, in: lines) {
            lines.replaceSubrange(range, with: passage.old)
            return true
        }
        return loosely(passage.old, of: passage, in: lines) != nil
    }

    /// Where the text of `side` stands, however it is set: next to one of the lines it had around
    /// it, or as the only one of its kind.
    private static func loosely(_ side: [Line], of passage: Passage, in lines: [Line]) -> Range<Int>? {
        let wanted = side.flatMap(bare)
        guard wanted.count >= 6 else { return nil }
        let texts = lines.map(bare)
        var found: [Range<Int>] = []
        for start in texts.indices where !texts[start].isEmpty && wanted.starts(with: texts[start]) {
            var end = start, at = 0
            while end < texts.count, at < wanted.count, wanted[at...].starts(with: texts[end]) { at += texts[end].count; end += 1 }
            if at == wanted.count { found.append(start..<end) }
        }
        guard !found.isEmpty else { return nil }
        let before = passage.lead.map(bare).last { !$0.isEmpty }, after = passage.trail.map(bare).first { !$0.isEmpty }
        let near = found.filter { range in
            before != nil && texts[..<range.lowerBound].last { !$0.isEmpty } == before || after != nil && texts[range.upperBound...].first { !$0.isEmpty } == after
        }
        guard var range = near.min(by: { abs($0.lowerBound - passage.line) < abs($1.lowerBound - passage.line) }) ?? (found.count == 1 ? found[0] : nil) else { return nil }
        // Empty lines it began or ended with.
        for line in side.prefix(while: isBlank) where range.lowerBound > 0 && isBlank(lines[range.lowerBound - 1]) && isBlank(line) { range = range.lowerBound - 1..<range.upperBound }
        for line in side.reversed().prefix(while: isBlank) where range.upperBound < lines.count - 1 && isBlank(lines[range.upperBound]) && isBlank(line) { range = range.lowerBound..<range.upperBound + 1 }
        return range
    }

    private static func bare(_ line: Line) -> Line {
        line.filter { !($0 <= 32 || $0 == UInt8(ascii: ",") || $0 == UInt8(ascii: ";") || $0 == UInt8(ascii: "'") || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "(") || $0 == UInt8(ascii: ")")) }
    }

    /// Whether this change was made to lines that `earlier` had written.
    func builds(on earlier: FileEdit) -> Bool {
        func passages(_ edit: FileEdit) -> [Passage] {
            switch edit.change {
            case .passages(let list), .piece(_, _, _, let list): return list
            case .whole(let before?, let after?): return Self.passages(from: before, to: after)
            default: return []
            }
        }
        let written = Set(passages(earlier).flatMap(\.new).filter { !Self.isBlank($0) })
        return passages(self).contains { $0.old.contains(where: written.contains) }
    }

    /// Where `wanted` stands in `lines`, the nearest to `line`. `alone`: only if it stands there once.
    private static func place(of wanted: [Line], near line: Int, in lines: [Line], alone: Bool) -> Int? {
        guard !wanted.isEmpty, wanted.count <= lines.count else { return nil }
        let last = lines.count - wanted.count
        func fits(_ at: Int) -> Bool {
            for index in wanted.indices where lines[at + index] != wanted[index] { return false }
            return true
        }
        if alone {
            var found: Int?
            for at in 0...last where fits(at) {
                if found != nil { return nil }
                found = at
            }
            return found
        }
        let start = min(max(line, 0), last)
        for distance in 0...max(start, last - start) {
            if start - distance >= 0, fits(start - distance) { return start - distance }
            if distance > 0, start + distance <= last, fits(start + distance) { return start + distance }
        }
        return nil
    }

    // MARK: A piece of text

    /// False where it can't be done for all of them. Then `text` is of no use.
    private static func replace(_ new: [UInt8], by old: [UInt8], everywhere: Bool, around: [Passage], inLinesAsWritten strict: Bool = true, in text: inout [UInt8]) -> Bool {
        guard !new.isEmpty else { return !around.isEmpty && around.reversed().allSatisfy { putBack(old, at: $0, in: &text) } }
        let places = Self.places(of: new, in: text)
        guard !places.isEmpty else { return false }
        if !everywhere {
            guard let at = best(places, count: new.count, around: around, strict: strict, in: text) else { return false }
            text.replaceSubrange(at..<at + new.count, with: old)
            return true
        }
        // Some of them may have been there before: only the ones the agent's lines show go.
        for passage in around.reversed() {
            var lines = Self.lines(of: text)
            let shown = lines.map(spaced), wanted = passage.lead + passage.new + passage.trail
            guard let at = place(of: wanted, near: passage.line - passage.lead.count, in: shown, alone: false) else { return false }
            let range = at + passage.lead.count..<at + passage.lead.count + passage.new.count
            var part = Self.text(of: Array(lines[range]))
            // Backwards through the part, for as long as it isn't what it was.
            for place in Self.places(of: new, in: part).reversed() where Self.lines(of: part).map(spaced) != passage.old {
                part.replaceSubrange(place..<place + new.count, with: old)
            }
            guard Self.lines(of: part).map(spaced) == passage.old else { return false }
            lines.replaceSubrange(range, with: Self.lines(of: part))
            text = Self.text(of: lines)
        }
        return !around.isEmpty
    }

    /// Of the places with the same text, the one that reads as the agent's lines do: a short text
    /// can stand in many, also where the agent's own is gone.
    private static func best(_ places: [Int], count: Int, around: [Passage], strict: Bool, in text: [UInt8]) -> Int? {
        guard let passage = around.first else { return places.count == 1 ? places[0] : nil }
        let lines = Self.lines(of: text)
        var starts: [Int] = [], offset = 0
        for line in lines { starts.append(offset); offset += line.count + 1 }
        func number(_ offset: Int) -> Int { (starts.partitioningIndex { $0 > offset }) - 1 }
        func score(_ at: Int) -> (Int, Int) {
            let first = number(at), last = number(at + count)
            var same = lines[first...last].map(spaced).filter { !isBlank($0) }.allSatisfy(passage.new.contains) ? 10 : 0
            for (index, line) in passage.lead.reversed().enumerated() where first - 1 - index >= 0 && spaced(lines[first - 1 - index]) == line { same += 1 }
            for (index, line) in passage.trail.enumerated() where last + 1 + index < lines.count && spaced(lines[last + 1 + index]) == line { same += 1 }
            return (same, -abs(first - passage.line))
        }
        let scores = places.map { (at: $0, score: score($0)) }
        guard let best = scores.max(by: { $0.score < $1.score }), best.score.0 >= 10 || !strict && places.count == 1 && best.score.0 > 1 else { return nil }
        return best.at
    }

    /// Text the agent took out: `old` goes back in where the lines read as they did before.
    private static func putBack(_ old: [UInt8], at passage: Passage, in text: inout [UInt8]) -> Bool {
        let lines = Self.lines(of: text), shown = lines.map(spaced)
        for around in stride(from: 3, through: 1, by: -1) {
            let lead = Array(passage.lead.suffix(around)), trail = Array(passage.trail.prefix(around))
            guard !lead.isEmpty || !trail.isEmpty || !passage.new.isEmpty else { return false }
            guard let at = place(of: lead + passage.new + trail, near: passage.line - lead.count, in: shown, alone: false) else {
                if place(of: lead + passage.old + trail, near: passage.line - lead.count, in: shown, alone: false) != nil { return true }
                continue
            }
            // From the end of the line before to the start of the line after.
            let first = at + lead.count, next = first + passage.new.count
            let start = lines[..<first].reduce(0) { $0 + $1.count + 1 } - (first > 0 ? 1 : 0)
            let end = min(text.count, lines[..<next].reduce(0) { $0 + $1.count + 1 })
            for offset in start...max(start, end) {
                var tried = text
                tried.insert(contentsOf: old, at: offset)
                let result = Self.lines(of: tried)
                guard result.count == lines.count - passage.new.count + passage.old.count, result[first..<first + passage.old.count].map(spaced) == passage.old,
                      result[..<first] == lines[..<first], Array(result[(first + passage.old.count)...]) == Array(lines[next...]) else { continue }
                text = tried
                return true
            }
        }
        return false
    }

    private static func places(of piece: [UInt8], in text: [UInt8]) -> [Int] {
        guard !piece.isEmpty, piece.count <= text.count else { return [] }
        var found: [Int] = []
        text.withUnsafeBytes { all in
            piece.withUnsafeBytes { wanted in
                var from = 0
                while from + wanted.count <= all.count, found.count < 5000,
                      let hit = memmem(all.baseAddress! + from, all.count - from, wanted.baseAddress!, wanted.count) {
                    let at = UnsafeRawPointer(hit) - all.baseAddress!
                    found.append(at)
                    from = at + wanted.count
                }
            }
        }
        return found
    }

    /// A line as Claude Code shows it: every tab at its start as two spaces.
    static func spaced(_ line: Line) -> Line {
        let tabs = line.prefix { $0 == 9 }.count
        return tabs == 0 ? line : Line(repeating: 32, count: tabs * 2) + line[tabs...]
    }

    /// Lines as Claude Code shows them, as they are in a file: in one that has nothing but tabs at
    /// the start of its lines they were tabs. Nil where it can't be told.
    private static func tabbed(_ passages: [Passage], in lines: [Line]) -> [Passage]? {
        guard lines.contains(where: { $0.first == 9 }) else { return passages }
        func isPlain(_ line: Line) -> Bool { line.first != 32 }
        if passages.allSatisfy({ ($0.lead + $0.old + $0.new + $0.trail).allSatisfy(isPlain) }) { return passages }
        // " * " of a comment has a space before it, also with tabs.
        guard !lines.contains(where: { $0.first == 32 && $0.dropFirst().first == 32 }) else { return nil }
        func tabbed(_ line: Line) -> Line {
            let spaces = line.prefix { $0 == 32 }.count
            return Line(repeating: 9, count: spaces / 2) + line[(spaces / 2 * 2)...]
        }
        return passages.map { Passage(line: $0.line, lead: $0.lead.map(tabbed), old: $0.old.map(tabbed), new: $0.new.map(tabbed), trail: $0.trail.map(tabbed)) }
    }

    // MARK: Lines

    /// A text that ends with a line end has an empty last line, so the ends come back as they were.
    static func lines(of text: [UInt8]) -> [Line] { text.split(separator: 10, omittingEmptySubsequences: false).map(Array.init) }
    static func text(of lines: [Line]) -> [UInt8] { Array(lines.joined(separator: CollectionOfOne(10))) }
    private static func isBlank(_ line: Line) -> Bool { line.allSatisfy { $0 == 32 || $0 == 9 || $0 == 13 } }

    /// What changed between two texts.
    static func passages(from before: [UInt8], to after: [UInt8]) -> [Passage] {
        let old = lines(of: before), new = lines(of: after)
        var start = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        var end = 0
        while end < min(old.count, new.count) - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        let oldMiddle = old[start..<old.count - end], newMiddle = new[start..<new.count - end]
        var gone = IndexSet(), came = IndexSet()
        if oldMiddle.count * newMiddle.count > 4_000_000 {
            gone.insert(integersIn: oldMiddle.indices); came.insert(integersIn: newMiddle.indices)
        } else {
            for change in Array(newMiddle).difference(from: Array(oldMiddle)) {
                switch change {
                case .remove(let offset, _, _): gone.insert(start + offset)
                case .insert(let offset, _, _): came.insert(start + offset)
                }
            }
        }
        var passages: [Passage] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            guard gone.contains(i) || came.contains(j) else { i += 1; j += 1; continue }
            let (from, to) = (i, j)
            while gone.contains(i) { i += 1 }
            while came.contains(j) { j += 1 }
            var (k, l) = (i, j)
            while k < old.count, k - i < 3, !gone.contains(k), !came.contains(l) { k += 1; l += 1 }
            var lead = from
            while lead > 0, from - lead < 3, !gone.contains(lead - 1), !came.contains(to - (from - lead) - 1) { lead -= 1 }
            passages.append(Passage(line: to, lead: Array(old[lead..<from]), old: Array(old[from..<i]), new: Array(new[to..<j]), trail: Array(old[i..<k])))
        }
        return passages
    }

    /// The runs of a unified diff's hunk that changed. `lines` start with " ", "-", "+" or "\".
    static func passages(line first: Int, hunk lines: [Line]) -> [Passage] {
        var passages: [Passage] = [], at = first, same: [Line] = []
        var open: Passage?
        // "\ No newline at end of file" is about the line above it; the other side has one, and so an
        // empty last line.
        var bare: (old: Bool, new: Bool) = (false, false), last: UInt8 = 32
        func close() {
            guard var passage = open else { return }
            if bare.old != bare.new { if bare.old { passage.new.append([]) } else { passage.old.append([]) } }
            passages.append(passage)
            open = nil
        }
        for line in lines {
            let text = Line(line.dropFirst())
            switch line.first {
            case UInt8(ascii: "-"), UInt8(ascii: "+"):
                if open != nil, !same.isEmpty { open?.trail = Array(same.prefix(3)); close() }
                if open == nil { open = Passage(line: at, lead: Array(same.suffix(3)), old: [], new: [], trail: []); same = [] }
                if line.first == UInt8(ascii: "-") { open?.old.append(text) } else { open?.new.append(text); at += 1 }
            case UInt8(ascii: "\\"):
                if last != UInt8(ascii: "+") { bare.old = true }
                if last != UInt8(ascii: "-") { bare.new = true }
                continue
            default:
                // An empty line can have lost its space on the way.
                same.append(line.isEmpty ? [] : text); at += 1
            }
            last = line.first ?? 32
        }
        if open != nil { open?.trail = Array(same.prefix(3)); close() }
        return passages
    }

    /// The changes in a unified diff.
    static func passages(inDiff diff: [UInt8]) -> [Passage] {
        var passages: [Passage] = [], hunk: [Line] = [], first = 0
        func close() { if !hunk.isEmpty { passages += Self.passages(line: first, hunk: hunk); hunk = [] } }
        var lines = lines(of: diff)
        if lines.last == [] { lines.removeLast() }
        for line in lines {
            if line.starts(with: Array("@@ ".utf8)) {
                close()
                // "@@ -3,4 +3,6 @@": with no lines on a side its number is the line before.
                let numbers = String(decoding: line, as: UTF8.self).split(separator: "+", maxSplits: 1).last?.prefix { $0.isNumber || $0 == "," }.split(separator: ",").compactMap { Int($0) } ?? []
                first = max(0, (numbers.first ?? 1) - (numbers.count > 1 && numbers[1] == 0 ? 0 : 1))
            } else if passages.isEmpty, hunk.isEmpty, line.starts(with: Array("--- ".utf8)) || line.starts(with: Array("+++ ".utf8)) {
                continue
            } else {
                hunk.append(line)
            }
        }
        close()
        return passages
    }
}

private extension Array {
    /// The first place where `belongs` holds, in an array that is ordered by it.
    func partitioningIndex(where belongs: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongs(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

// MARK: - What the agents record

extension FileEdit {
    private static func bytes(_ text: Any?) -> [UInt8]? { (text as? String).map { unix(Array($0.utf8)) } }

    /// Without the "\r" of Windows line ends.
    static func unix(_ text: [UInt8]) -> [UInt8] {
        guard text.contains(13) else { return text }
        var out: [UInt8] = []
        out.reserveCapacity(text.count)
        for (index, byte) in text.enumerated() where byte != 13 || index + 1 >= text.count || text[index + 1] != 10 { out.append(byte) }
        return out
    }

    /// The change in a record of Claude Code's: what a tool that writes files returned.
    public static func claude(_ record: [String: Any]) -> FileEdit? {
        guard let result = record["toolUseResult"] as? [String: Any] else { return nil }
        // A file can be named from the folder the agent was in.
        func whole(_ path: Any?) -> String? {
            guard let path = path as? String, !path.isEmpty else { return nil }
            let folder = URL(fileURLWithPath: record["cwd"] as? String ?? "/", isDirectory: true)
            return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, relativeTo: folder).standardizedFileURL.path
        }
        if let path = whole(result["notebook_path"]) {
            guard result["error"] as? String ?? "" == "" else { return nil }
            guard let before = bytes(result["original_file"]), let after = bytes(result["updated_file"]) else { return FileEdit(path: path, change: .unknown) }
            return FileEdit(path: path, change: .whole(before: before, after: after))
        }
        guard let path = whole(result["filePath"]), let patch = result["structuredPatch"] as? [[String: Any]] else { return nil }
        let before = bytes(result["originalFile"]) ?? bytes(result["originalFileContents"])
        let around = patch.flatMap { hunk in
            passages(line: max(0, (hunk["newStart"] as? Int ?? 1) - 1), hunk: (hunk["lines"] as? [String] ?? []).map { Line($0.utf8) })
        }
        if let content = bytes(result["content"]) {
            if result["type"] as? String == "create" { return FileEdit(path: path, change: .whole(before: nil, after: content)) }
            if let before { return FileEdit(path: path, change: .whole(before: before, after: content)) }
            return FileEdit(path: path, change: earlier(content, around))
        }
        var pieces = result["edits"] as? [[String: Any]] ?? []
        if pieces.isEmpty { pieces = [["old_string": result["oldString"] ?? "", "new_string": result["newString"] ?? "", "replace_all": result["replaceAll"] ?? false]] }
        if let before, let after = applied(pieces, to: before) { return FileEdit(path: path, change: .whole(before: before, after: after)) }
        guard pieces.count == 1, let old = bytes(pieces[0]["old_string"]), let new = bytes(pieces[0]["new_string"]) else { return FileEdit(path: path, change: .unknown) }
        return FileEdit(path: path, change: .piece(old: old, new: new, everywhere: pieces[0]["replace_all"] as? Bool ?? false, around: around))
    }

    private static func applied(_ pieces: [[String: Any]], to before: [UInt8]) -> [UInt8]? {
        var text = before
        for piece in pieces {
            guard let old = bytes(piece["old_string"]), let new = bytes(piece["new_string"]) else { return nil }
            let all = places(of: old, in: text)
            guard let first = all.first else { return nil }
            for place in (piece["replace_all"] as? Bool == true ? all : [first]).reversed() { text.replaceSubrange(place..<place + old.count, with: new) }
        }
        return text
    }

    /// A long file that was written anew: only the lines that changed are on record.
    private static func earlier(_ content: [UInt8], _ around: [Passage]) -> Change {
        guard !around.isEmpty, let passages = tabbed(around, in: lines(of: content)) else { return .unknown }
        return .passages(passages)
    }

    /// One of the files a change of Codex's touched.
    public static func codex(_ change: [String: Any]) -> FileEdit? {
        guard let path = change["path"] as? String, var diff = bytes(change["diff"]) else { return nil }
        let kind = change["kind"] as? [String: Any], to = kind?["move_path"] as? String
        switch kind?["type"] as? String {
        case "add": return FileEdit(path: path, change: .whole(before: nil, after: diff))
        case "delete": return FileEdit(path: path, change: .whole(before: diff, after: nil))
        default:
            // Codex says below the diff where the file went.
            if to != nil, let note = places(of: Array("\n\nMoved to: ".utf8), in: diff).last { diff = Array(diff[..<note]) }
            return FileEdit(path: to ?? path, from: to == nil ? nil : path, change: .passages(passages(inDiff: diff)))
        }
    }

    /// An edit of Gemini's, which tells the whole file before and after.
    public static func gemini(path: String, before: String?, after: String?) -> FileEdit {
        FileEdit(path: path, change: .whole(before: bytes(before), after: bytes(after)))
    }
}

// MARK: - All of them

/// A file as it is and as it was before an agent's changes.
public struct FileReturn: Equatable, Identifiable, Sendable {
    public let path: String
    /// Nil where there is no file.
    public let now: Data?, then: Data?
    /// How many of the agent's changes stay, because the file was changed there since.
    public let stays: Int
    /// The lines that came with the agent's changes, and the ones that went.
    public let added: Int, removed: Int

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var changes: Bool { now != then }

    /// Takes `edits`, oldest first, back from the files as they are. Files that nothing changes in
    /// aren't listed, unless changes stay in them.
    public static func plan(_ edits: [FileEdit], read: (String) -> Data?) -> [FileReturn] {
        struct File { var now: Data?; var text: [UInt8]?; var windows = false; var missed: [(edit: FileEdit, stays: Int)] = [] }
        var files: [String: File] = [:], order: [String] = []
        func open(_ path: String) {
            guard files[path] == nil else { return }
            let data = read(path), raw = data.map(Array.init)
            var file = File(now: data, text: raw)
            if let raw {
                let ends = raw.count { $0 == 10 }, unix = FileEdit.unix(raw)
                // Only where every line ends that way can they all be put back.
                if ends > 0, raw.count - unix.count == ends { file.text = unix; file.windows = true }
            }
            files[path] = file
            order.append(path)
        }
        for edit in merged(edits).reversed() {
            open(edit.path)
            let outcome = edit.undo(in: &files[edit.path]!.text)
            if outcome.stays > 0 { files[edit.path]!.missed.append((edit, outcome.stays)) }
            // Back to a state before this one: then so are the changes that were made to it.
            if outcome.wasBack { files[edit.path]!.missed.removeAll { $0.edit.builds(on: edit) } }
            guard let from = edit.from, from != edit.path, let text = files[edit.path]?.text else { continue }
            open(from)
            guard files[from]!.text == nil else { files[edit.path]!.missed.append((edit, 1)); continue }
            files[from]!.text = text
            files[from]!.windows = files[edit.path]!.windows
            files[edit.path]!.text = nil
        }
        return order.reversed().compactMap { path in
            guard let file = files[path] else { return nil }
            let then = file.text.map { text in
                Data(file.windows ? FileEdit.text(of: FileEdit.lines(of: text)).flatMap { $0 == 10 ? [13, 10] : [$0] } : text)
            }
            let stays = file.missed.reduce(0) { $0 + $1.stays }
            guard then != file.now || stays > 0 else { return nil }
            let lines = FileEdit.count(from: then, to: file.now)
            return FileReturn(path: path, now: file.now, then: then, stays: stays, added: lines.added, removed: lines.removed)
        }
    }

    /// Changes to a file that follow on each other as one: what was only there in between doesn't
    /// matter then.
    private static func merged(_ edits: [FileEdit]) -> [FileEdit] {
        var list: [FileEdit] = [], last: [String: Int] = [:]
        for edit in edits {
            if edit.from == nil, let at = last[edit.path], case .whole(let start, let middle) = list[at].change, case .whole(let before, let end) = edit.change, middle == before {
                list[at].change = .whole(before: start, after: end)
                continue
            }
            if let from = edit.from { last[from] = nil }
            last[edit.path] = edit.from == nil ? list.count : nil
            list.append(edit)
        }
        return list
    }
}

extension FileEdit {
    /// How many lines came and went between two states of a file.
    static func count(from before: Data?, to after: Data?) -> (added: Int, removed: Int) {
        func lines(_ data: Data) -> Int { data.isEmpty ? 0 : data.count { $0 == 10 } + (data.last == 10 ? 0 : 1) }
        guard let before else { return (after.map(lines) ?? 0, 0) }
        guard let after else { return (0, lines(before)) }
        let passages = passages(from: Array(before), to: Array(after))
        return (passages.reduce(0) { $0 + $1.new.count }, passages.reduce(0) { $0 + $1.old.count })
    }
}
