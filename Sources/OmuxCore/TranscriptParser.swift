import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(AppKit)
import AppKit
#endif

/// Reads Claude Code's transcript records into events: what was said, called and returned,
/// with nothing of how it is shown.
public enum TranscriptParser {
    /// Built once: a formatter costs more than parsing the record it stamps. Both are thread-safe.
    nonisolated(unsafe) static let fractionalDates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) static let wholeDates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    /// Pasted and returned images beyond these are left out: the page carries every image on each change.
    public static let maxImageChars = 1_000_000

    public struct Meta: Equatable {
        public var messageID: String?
        public var model: String?
        public var context: Int?
        public var output: Int?
    }

    public enum Event {
        case user(String, images: [String], Date?)
        case assistant(String, Date?, Meta?)
        /// A message's model and token usage, once per message, text or not.
        case usage(Meta)
        case thinking(String, Date?)
        case tool(ToolRow, Date?)
        case result(id: String, text: String, error: Bool, images: [String], Date?)
        /// The agent a call started, or continued with a message.
        case agent(call: String, id: String)
        /// What changed in a file that a call wrote anew: the call itself holds all of it.
        case rewrote(call: String, patch: String)
        case todos([Todo], Date?)
        case note(String)
        /// What the agent had left running reported after its turn: it goes on by itself.
        case woken(Date?)
        /// A slash command the user ran, and what it printed.
        case command(name: String, args: String)
        case commandOutput(String)
        /// Claude Code's queue: a prompt sent while it worked, one it took in the middle of the
        /// turn (those never get a record of their own), one it will take at the next turn, and
        /// one it dropped.
        case queued(String, Date?)
        case absorbed(String, Date?)
        case taken(String)
        case unqueued(String)
        /// One waiting prompt taken at the turn's end; its record follows.
        case dequeued
        /// The summary Claude Code wrote when it compacted the context, folded like thinking.
        case summary(String)
        /// Claude Code's remote-control status, with the link to continue elsewhere.
        case bridge(String)
        /// Claude Code's goal was set, checked, paused or cleared.
        case goal(SessionGoal.Mark)
        /// The conversation was compacted, to this many tokens when the record says so.
        case compacted(Int?)
        /// Where the record of the events after this one stands: behind which other one ("" for none,
        /// nil when it doesn't say), and which conversation it was copied from, as /branch does.
        case record(id: String, parent: String?, copiedFrom: String?)
    }

    /// A record's events behind its place. Every record has one, also those that say nothing:
    /// Claude Code's own notices are links in the chain too.
    public static func placedEvents(of object: [String: Any]) -> [Event] {
        guard let id = object["uuid"] as? String else { return events(of: object) }
        // A subagent's records within the file are a chain of their own.
        let parent = object["isSidechain"] as? Bool == true ? nil : object["parentUuid"].flatMap { $0 is NSNull ? "" : $0 as? String }
        return [.record(id: id, parent: parent, copiedFrom: (object["forkedFrom"] as? [String: Any])?["sessionId"] as? String)] + events(of: object)
    }

    public static func date(of object: [String: Any]) -> Date? {
        guard let stamp = object["timestamp"] as? String else { return nil }
        return fractionalDates.date(from: stamp) ?? wholeDates.date(from: stamp)
    }

    /// The image types Claude Code records, which are also all the page draws.
    static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// An image block as a data URL for the page. Its type and its bytes end up inside an
    /// attribute there, and a record holds whatever its writer put in it: a tool's result, or a
    /// transcript copied from another machine. So only an image type by name, and only base64;
    /// a block that is anything else isn't a picture.
    public static func dataURL(of item: [String: Any]) -> String? {
        guard let source = item["source"] as? [String: Any], source["type"] as? String == "base64",
              let data = source["data"] as? String, !data.isEmpty, data.utf8.count < maxImageChars else { return nil }
        let type = source["media_type"] as? String ?? "image/png"
        guard imageTypes.contains(type), data.utf8.allSatisfy(isBase64) else { return nil }
        return "data:\(type);base64,\(data)"
    }

    private static func isBase64(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="): return true
        default: return false
        }
    }

    /// Claude Code writes one JSON object per line: user turns (prompts and tool results),
    /// assistant turns (text, thinking and tool calls), and housekeeping records.
    public static func events(of object: [String: Any]) -> [Event] {
        var events: [Event] = []
        let message = object["message"] as? [String: Any]
        switch object["type"] as? String {
        case "queue-operation":
            if object["operation"] as? String == "dequeue" { return [.dequeued] }
            guard let content = object["content"] as? String else { return [] }
            let text = typed(content)
            // Injected records (task notifications, agent messages) pass through the queue too.
            guard !text.isEmpty, !text.hasPrefix("<") else { return [] }
            let shown = cap(inlineImages(in: text, thumbnails: false).text)
            switch object["operation"] as? String {
            case "enqueue": return [.queued(shown, date(of: object))]
            case "popAll": return [.taken(shown)]
            case "remove":
                // Handed to the agent, mid-turn or otherwise, as against pulled back or dropped.
                let delivered = ["absorbed_mid_turn", "delivered_to_agent"].contains(object["reason"] as? String ?? "")
                return [delivered ? .absorbed(shown, date(of: object)) : .unqueued(shown)]
            default: return []
            }
        case "user":
            // Claude Code's own reminders and notices, not something the user typed.
            if object["isMeta"] as? Bool == true { return [] }
            if object["isCompactSummary"] as? Bool == true {
                let text = Transcript.text(of: message?["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? [] : [.summary(cap(text))]
            }
            let time = date(of: object)
            if let items = message?["content"] as? [[String: Any]] {
                let results = items.filter { $0["type"] as? String == "tool_result" }
                if results.count == 1, let call = results[0]["tool_use_id"] as? String, let about = object["toolUseResult"] as? [String: Any] {
                    if let id = (about["agentId"] ?? about["resumedAgentId"] ?? about["runId"] ?? (about["pin"] as? [String: Any])?["id"]) as? String {
                        events.append(.agent(call: call, id: id))
                    }
                    if about["type"] as? String == "update", let patch = unified(about["structuredPatch"]) {
                        events.append(.rewrote(call: call, patch: patch))
                    }
                }
                var texts: [String] = []
                var images: [String] = []
                for item in items {
                    switch item["type"] as? String {
                    case "tool_result":
                        let text = Transcript.text(of: item["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let pictures = (item["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }.compactMap(dataURL)
                        events.append(.result(id: item["tool_use_id"] as? String ?? "", text: text, error: item["is_error"] as? Bool ?? false, images: pictures, time))
                    case "text":
                        texts.append(item["text"] as? String ?? "")
                    case "image":
                        if let url = dataURL(of: item) { images.append(url) }
                    default:
                        break
                    }
                }
                events.append(contentsOf: userEvents(texts.joined(separator: "\n"), images: images, time: time))
            } else if let text = message?["content"] as? String {
                events.append(contentsOf: shellEvents(text, of: object) ?? userEvents(text, images: [], time: time))
            }
        case "assistant":
            let time = date(of: object)
            let model = message?["model"] as? String
            // Claude Code writes its own notices as "<synthetic>" assistant messages: no model, no usage.
            let synthetic = model?.hasPrefix("<") == true
            var meta = Meta(messageID: message?["id"] as? String, model: synthetic ? nil : model)
            if !synthetic, let usage = message?["usage"] as? [String: Any] {
                let input = usage["input_tokens"] as? Int ?? 0
                let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
                let cacheWrite = usage["cache_creation_input_tokens"] as? Int ?? 0
                meta.context = input + cacheRead + cacheWrite
                meta.output = usage["output_tokens"] as? Int
                events.append(.usage(meta))
            }
            for item in message?["content"] as? [[String: Any]] ?? [] {
                switch item["type"] as? String {
                case "text":
                    let text = cap((item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                    guard !text.isEmpty else { continue }
                    events.append(synthetic ? .note(notice(text)) : .assistant(text, time, meta))
                case "thinking":
                    let text = cap((item["thinking"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                    if !text.isEmpty { events.append(.thinking(text, time)) }
                case "tool_use":
                    let name = item["name"] as? String ?? "Tool"
                    let input = item["input"] as? [String: Any] ?? [:]
                    let id = item["id"] as? String ?? UUID().uuidString
                    if name == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
                        events.append(.todos(todos.map { Todo(text: $0["content"] as? String ?? "", status: $0["status"] as? String ?? "pending") }, time))
                        continue
                    }
                    let row = tool(id: id, name: name, input: input)
                    events.append(.tool(row, time))
                default:
                    break
                }
            }
        case "attachment":
            if let mark = (object["attachment"] as? [String: Any]).flatMap(SessionGoal.Mark.init(attachment:)) { events.append(.goal(mark)) }
        case "system":
            switch object["subtype"] as? String {
            case "informational":
                guard let text = object["content"] as? String else { break }
                if text.hasPrefix("Goal paused") { events.append(.goal(.paused)) }
                // After an error that won't go away by itself: the notice says which, and how to go on.
                if text.hasPrefix("Goal cleared") { events += [.goal(.cleared), .note(notice(text))] }
            case "compact_boundary": events.append(.compacted((object["compactMetadata"] as? [String: Any])?["postTokens"] as? Int))
            case "bridge_status": if let text = object["content"] as? String, !text.isEmpty { events.append(.bridge(text)) }
            // What a slash command printed, the way Claude Code 2.1 records it.
            case "local_command": if let text = object["content"] as? String, let out = element("local-command-stdout", in: text) { events.append(.commandOutput(out)) }
            default: break
            }
        default:
            break
        }
        return events
    }

    /// A Claude Code tool call as a row: what it is about, the edit it makes, the questions it asks.
    public static func tool(id: String, name: String, input: [String: Any]) -> ToolRow {
        let summary = Transcript.summary(name: name, input: input)
        var row = ToolRow(id: id, name: name, detail: summary.hasPrefix(name + " ") ? String(summary.dropFirst(name.count + 1)) : "")
        (row.old, row.new) = edit(of: name, input: input)
        if let command = input["command"] as? String, !command.isEmpty {
            row.command = ToolWords.command(command)
            row.title = ToolWords.title(input["description"] as? String)
        }
        row.path = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String
        if name == "AskUserQuestion", let questions = input["questions"] as? [[String: Any]] {
            row.questions = questions.map { q in
                let options = (q["options"] as? [[String: Any]] ?? []).filter { $0["label"] is String }
                return Question(text: q["question"] as? String ?? "",
                                header: q["header"] as? String,
                                options: options.map { $0["label"] as? String ?? "" },
                                descriptions: options.map { $0["description"] as? String ?? "" },
                                multi: q["multiSelect"] as? Bool ?? false)
            }
        }
        return row
    }

    /// A text block longer than this is cut; the terminal keeps the rest.
    /// Paths of images on this Mac in a prompt, as a pasted or attached image lands there: the
    /// text without them, and each as a small data URL for the bubble. Only absolute paths to
    /// files that exist count, so a file name in prose is left alone.
    public static func inlineImages(in text: String, thumbnails: Bool = true) -> (text: String, images: [String]) {
        var out = text
        var images: [String] = []
        for (path, range) in imagePaths(in: text).reversed() {
            guard let whole = Range(range, in: out) else { continue }
            if thumbnails, let url = thumbnail(of: path) { images.insert(url, at: 0) }
            out.removeSubrange(whole)
        }
        guard !images.isEmpty || out != text else { return (text, []) }
        let cleaned = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, images)
    }

    /// The image files a prompt names, in order and each once.
    public static func imageFiles(in text: String) -> [String] {
        var seen: Set<String> = []
        return imagePaths(in: text).map(\.path).filter { seen.insert($0).inserted }
    }

    private static let imagePattern = try! NSRegularExpression(pattern: #"(?:"((?:/|~/)[^"\n]+\.(?:png|jpe?g|gif|webp|heic|tiff?))"|((?:/|~/)\S+\.(?:png|jpe?g|gif|webp|heic|tiff?)))"#, options: .caseInsensitive)

    /// Where a prompt names an image file, quotes included, and the file. Unchecked for one on
    /// another machine.
    public static func imagePaths(in text: String, checked: Bool = true) -> [(path: String, range: NSRange)] {
        guard text.contains("/") else { return [] }
        return imagePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            let quoted = Range(match.range(at: 1), in: text).map { String(text[$0]) }
            guard let path = quoted ?? Range(match.range(at: 2), in: text).map({ String(text[$0]) }) else { return nil }
            guard checked else { return (path, match.range) }
            let full = (path as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: full) ? (full, match.range) : nil
        }
    }

    /// A JPEG at most 900 px on its long side, as a data URL; nil for anything that isn't an image.
    public static func thumbnail(of path: String) -> String? {
        (try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)).flatMap { thumbnail(of: $0) }
    }

    static func thumbnail(of picture: Data) -> String? {
        #if canImport(AppKit) && canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 900,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
        #else
        // No image codecs in Foundation on Linux: the session host sends paths, and the app
        // that shows the transcript makes the thumbnails.
        return nil
        #endif
    }

    public static func cap(_ text: String) -> String {
        text.count > 100_000 ? String(text.prefix(100_000)) + "\n…" : text
    }

    /// The passages Claude Code recorded of a change, as one diff.
    static func unified(_ passages: Any?) -> String? {
        let text = (passages as? [[String: Any]] ?? []).map { passage in
            func at(_ start: String, _ count: String) -> String { "\(passage[start] as? Int ?? 0),\(passage[count] as? Int ?? 0)" }
            let lines = (passage["lines"] as? [String] ?? []).filter { !$0.hasPrefix("\\") }
            return (["@@ -\(at("oldStart", "oldLines")) +\(at("newStart", "newLines")) @@"] + lines).joined(separator: "\n")
        }.joined(separator: "\n")
        return text.isEmpty ? nil : cap(text)
    }

    /// Claude Code's own words, an error for the most part: whole, unless they run on and on.
    private static func notice(_ text: String) -> String {
        text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    /// What an edit replaced and wrote, capped so a huge file doesn't flood the page.
    public static func edit(of tool: String, input: [String: Any]) -> (String?, String?) {
        func cap(_ s: String?) -> String? { s.map { $0.count > 20000 ? String($0.prefix(20000)) + "\n…" : $0 } }
        switch tool {
        case "Edit":
            return (cap(input["old_string"] as? String), cap(input["new_string"] as? String))
        case "Write":
            return (nil, cap(input["content"] as? String))
        case "NotebookEdit":
            return (nil, cap(input["new_source"] as? String))
        case "MultiEdit":
            let edits = input["edits"] as? [[String: Any]] ?? []
            let old = edits.compactMap { $0["old_string"] as? String }.joined(separator: "\n")
            let new = edits.compactMap { $0["new_string"] as? String }.joined(separator: "\n")
            return (cap(old), cap(new))
        case "ExitPlanMode":
            return (nil, cap(input["plan"] as? String))
        default:
            return (nil, nil)
        }
    }

    /// A typed prompt, or what Claude Code records as prompts without the user typing it:
    /// slash commands and their output, interruptions, background agent notifications, and
    /// other injected records.
    /// A prompt as it was typed, out of the record that holds it: without the reminders Claude
    /// Code attaches and the <pasted_content id="…"> wrapper it puts around pasted text. Prompt
    /// records and queue records both go through here, so they agree on what a prompt is.
    public static func typed(_ raw: String) -> String {
        var text = raw
        while let start = text.range(of: "<system-reminder>"), let end = text.range(of: "</system-reminder>", range: start.upperBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        if text.contains("<pasted_content") {
            text = text.replacingOccurrences(of: #"\n?</?pasted_content[^>]*>\n?"#, with: "\n", options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What two forms of one prompt share, for telling that a record is a prompt's echo: the
    /// start of the text with its whitespace evened out. A record's text may be cut where it is
    /// long, and spaced differently where an image path was taken out of it or a number stands for it.
    /// Claude Code's queue names a "!command" without its "!".
    public static func matchKey(_ text: String) -> String {
        String(withoutImageMarks(text).drop { $0 == "!" || $0.isWhitespace }.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(2000))
    }

    /// Claude Code writes "[Image #2]" where a picture was put into a prompt.
    private static func withoutImageMarks(_ text: String) -> String {
        guard text.contains("[Image #") else { return text }
        return text.replacingOccurrences(of: #" ?\[Image #\d+\]"#, with: "", options: .regularExpression)
    }

    /// A slash command, as "/compact", "/plugin:review" and "/apps/web:deploy" are, and not a
    /// file's path at the start.
    public static func isCommand(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let word = text.dropFirst().prefix { !$0.isWhitespace }
        guard word.contains("/") else { return true }
        // A skill of one folder names it. A line's number after a file is no name.
        guard let colon = word.lastIndex(of: ":") else { return false }
        let name = word[word.index(after: colon)...]
        return name.first?.isLetter == true && !name.contains("/") && !word[..<colon].contains(".")
    }

    public static func userEvents(_ raw: String, images: [String], time: Date?) -> [Event] {
        let text = typed(raw)
        guard !text.isEmpty || !images.isEmpty else { return [] }
        if let name = element("command-name", in: text) {
            let command = name.hasPrefix("/") ? String(name.dropFirst()) : name, args = element("command-args", in: text) ?? ""
            // A goal starts a turn like a message does; the other commands only leave a note.
            if command == "goal", SessionGoal.sets(args) { return [.user(cap("/goal " + args), images: [], time)] }
            return [.command(name: command, args: args)]
        }
        if text.hasPrefix("[Request interrupted") { return [.note("Interrupted")] }
        // A record that is one XML element start to end was injected, not typed.
        if let tagRange = text.range(of: #"^<[a-z][\w-]*>"#, options: .regularExpression),
           case let tag = String(text[tagRange].dropFirst().dropLast()), text.hasSuffix("</\(tag)>") {
            switch tag {
            case "task-notification":
                return [.woken(time), .note(element("summary", in: text) ?? "Background agent finished")]
            case "local-command-stdout":
                return [.commandOutput(element("local-command-stdout", in: text) ?? "")]
            default:
                return []
            }
        }
        if text.hasPrefix("<local-command") { return [] }
        let inline = inlineImages(in: images.isEmpty ? text : withoutImageMarks(text).trimmingCharacters(in: .whitespacesAndNewlines))
        return [.user(cap(inline.text), images: images + inline.images, time)]
    }

    /// A command the user ran with "!": one record says which, the next one what it printed. As a
    /// message, that output stood in the user's own bubble, tags and all.
    private static func shellEvents(_ text: String, of object: [String: Any]) -> [Event]? {
        let time = date(of: object)
        if text.hasPrefix("<bash-input>"), let command = element("bash-input", in: text) {
            let row = tool(id: object["uuid"] as? String ?? "", name: "Bash", input: ["command": command])
            return [.user(cap("!" + command), images: [], time), .tool(row, time)]
        }
        guard text.hasPrefix("<bash-stdout>") || text.hasPrefix("<bash-stderr>") else { return nil }
        let printed = ["bash-stdout", "bash-stderr"].compactMap { element($0, in: text) }.filter { !$0.isEmpty }.joined(separator: "\n")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        return [.result(id: object["parentUuid"] as? String ?? "", text: printed, error: false, images: [], time)]
    }

    public static func element(_ tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>"), let end = text.range(of: "</\(tag)>", range: start.upperBound..<text.endIndex) else { return nil }
        return text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What a slash command did, in a few words; nil for commands whose effect shows on its own.
    public static func describe(command name: String, args: String) -> String? {
        let args = args.trimmingCharacters(in: .whitespaces)
        switch name {
        case "model": return args.isEmpty ? "Model picker opened" : "Model changed to \(args)"
        case "effort": return args.isEmpty ? "Effort picker opened" : "Effort changed to \(args)"
        case "clear": return "Conversation cleared"
        case "compact": return nil
        case "resume": return "Resumed a conversation"
        default: return "Ran /\(name)" + (args.isEmpty ? "" : " " + args)
        }
    }

    public static func isRestartRefusal(_ output: String) -> Bool {
        output.contains("Can't restart while Remote Control is connected")
    }

    /// The first line of a command's output, short enough for a note.
    public static func commandSummary(_ output: String) -> String? {
        guard var line = output.split(separator: "\n").first.map(String.init) else { return nil }
        line = line.replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
        if let cut = line.range(of: " (") { line = String(line[..<cut.lowerBound]) }
        if line.count > 140 { line = String(line.prefix(140)) + "…" }
        return line.isEmpty ? nil : line
    }

    // MARK: Applying
}
