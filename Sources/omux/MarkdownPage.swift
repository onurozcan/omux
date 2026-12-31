import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A Markdown file to read: a page in the chat's look (Resources/transcript/document.*), with
/// tables, tasks, notes, pictures, coloured code, find, and links that open the file they name.
/// A file can come from anywhere, so nothing in it runs and nothing is loaded from the network.
struct MarkdownPage: NSViewRepresentable {
    let reader: MarkdownReader
    let url: URL
    /// Shown instead of what is in the file: text that is in none, which `url` then only names.
    var text: String?
    /// The project's folder: pictures come from it or from the file's own folder, and nowhere else.
    let root: URL
    let wrapCode: Bool
    let theme: Theme

    func makeNSView(context: Context) -> WKWebView { reader.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) { reader.show(url, text: text, root: root, wrapCode: wrapCode, theme: theme) }
    static func dismantleNSView(_ view: WKWebView, coordinator: ()) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "omux")
        (view.navigationDelegate as? MarkdownReader)?.leave(view)
    }
}

/// The page's other half: gives it the file and follows what is asked for on it.
@MainActor
final class MarkdownReader: NSObject, ObservableObject {
    struct Heading: Equatable { let level: Int, text: String }

    @Published private(set) var headings: [Heading] = []
    /// The text selected on the page.
    @Published var selection = ""
    /// Shows another file, which a link on the page of the first one names.
    var open: (_ from: URL, _ to: URL) -> Void = { _, _ in }

    private weak var view: PageWebView?
    /// The page is loaded and can be talked to.
    private var ready = false
    private var url: URL?
    private var file: FileDocument?
    private var text: String?
    private var following: Set<AnyCancellable> = []
    private var root = URL(fileURLWithPath: "/")
    private var wrapCode = true
    private var theme = Theme.black
    /// What the page has, so that it isn't told twice.
    private var shown: (path: String, text: String)?
    private var shownLook = ""
    /// The heading a link names in the file it opens.
    private var landing: (path: String, heading: String)?
    /// The pictures being read. One the page has stopped asking for must not be answered.
    private var loading: Set<ObjectIdentifier> = []
    /// They are read one after the other, and so many bytes of them are left: a file can name the
    /// same large one a thousand times.
    private var reading: Task<Void, Never>?
    private var left = 0
    /// A text is being drawn, and the next one waits: of a file that is written faster than it is
    /// drawn, only the newest text is.
    private var drawing = false
    /// Texts that took the page too long: they are shown as they are written.
    private static var heavy: Set<Int> = []
    /// How often the page is still asked whether it is done.
    private var checks = 0
    private var watching = false

    /// Where the page is. The tests have their own.
    static var folder = Bundle.main.resourceURL?.appendingPathComponent("transcript", isDirectory: true)

    func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "omux")
        config.setURLSchemeHandler(self, forURLScheme: "omux-picture")
        let view = PageWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        view.unregisterDraggedTypes()
        (ready, drawing) = (false, false)
        // Read anew: meanwhile the editor may have dropped what was typed.
        url = nil
        self.view = view
        if let folder = Self.folder { view.loadFileURL(folder.appendingPathComponent("document.html"), allowingReadAccessTo: folder) }
        return view
    }

    func show(_ url: URL, text: String? = nil, root: URL, wrapCode: Bool, theme: Theme) {
        (self.text, self.root, self.wrapCode, self.theme) = (text, root, wrapCode, theme)
        if self.url != url {
            self.url = url
            file = text == nil ? FileDocument(url: url) : nil
            // The text's size, font and width are the chat's, and change in Settings.
            following = [NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.dress() }]
            // Told before the change: the page is drawn once it has happened.
            file?.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.draw() }.store(in: &following)
        }
        dress()
        draw()
    }

    /// With its page gone the file isn't followed: that would read it at each change, for nothing.
    fileprivate func leave(_ left: WKWebView) {
        if left === view { (url, file, following) = (nil, nil, []) }
    }

    func go(to heading: Int) { run("doc.go(\(heading))") }
    func find() {
        view?.window?.makeFirstResponder(view)
        run("doc.find()")
    }

    private func run(_ script: String) {
        if ready { view?.evaluateJavaScript(script) }
    }

    private func dress() {
        let look = "doc.setTheme(\(TranscriptWebView.Coordinator.themeJSON(theme, style: .current))); doc.setWrap(\(wrapCode))"
        guard ready, look != shownLook else { return }
        shownLook = look
        run(look)
    }

    private func draw() {
        // What was typed in the editor shows before it is saved.
        guard ready, !drawing, let url, let text = text ?? FileDocument.draft(of: url) ?? file?.text else { return }
        let path = url.path
        let heading = landing?.path == path ? landing?.heading : nil
        if shown?.path != path || shown?.text != text || heading != nil {
            landing = nil
            shown = (path, text)
            var doc: [String: Any] = ["path": path, "text": text, "line": FileDocument.places[path] ?? 0, "hash": heading ?? ""]
            if text.isEmpty, let error = file?.error { doc["error"] = error }
            // What an agent said, not a file: a tag in it is what it wrote, not markup.
            if self.text != nil { doc["said"] = true }
            if Self.heavy.contains(text.hashValue) { doc["plain"] = true }
            left = 200_000_000
            drawing = true
            view?.evaluateJavaScript("doc.show(\(Self.json(doc)))") { [weak self] _, _ in
                self?.drawing = false
                self?.draw()
            }
            watch()
        }
        if let line = file?.takeLine() { run("doc.goTo(\(line))") }
    }

    /// A few kilobytes can be written so that drawing them takes hours, or all of the Mac's memory.
    /// A page that isn't done in time is ended, and starts over with the text as it is written. It is
    /// asked three times, since pictures and tables are laid out after the text is in.
    private func watch() {
        checks = 3
        guard !watching else { return }
        watching = true
        Task { [weak self] in
            while let self, checks > 0, let view, let text = shown?.text {
                checks -= 1
                if await !view.answers() { Self.heavy.insert(text.hashValue); view.end() }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.watching = false
        }
    }

    private static func json(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8), as: UTF8.self)
    }

    /// A link to a file. One in a file on another machine is a path there, and is fetched like any other.
    private func follow(_ path: String, heading: String, line: Int) {
        guard let url else { return }
        if let origin = RemoteFiles.origin(of: url) {
            let folder = (origin.path as NSString).deletingLastPathComponent
            let there = path.hasPrefix("/") || path.hasPrefix("~") ? path : folder + "/" + path
            Store.shared.previewRequest = there
            FileDocument.name(line, in: there)
        } else if let target = Self.target(path, in: url, root: root) {
            if !heading.isEmpty { landing = (target.path, heading) }
            if target.path == url.path { draw() } else { open(url, target); FileDocument.name(line, in: target.path) }
        } else {
            Notices.shared.post("Couldn't find \(path)", detail: text == nil ? "\(url.lastPathComponent) links to it." : "", isError: true)
        }
    }

    /// The file or folder that `path` means in `document`: beside it, else from the project's
    /// folder, where a leading slash starts too, as it does on GitHub.
    nonisolated static func target(_ path: String, in document: URL, root: URL, where fits: (String) -> Bool = { _ in true }) -> URL? {
        let relative = String(path.drop { $0 == "/" })
        let places = path.hasPrefix("~/") ? [URL(fileURLWithPath: (path as NSString).expandingTildeInPath)]
            : path.hasPrefix("/") ? [root.appendingPathComponent(relative), URL(fileURLWithPath: path)]
            : [document.deletingLastPathComponent().appendingPathComponent(path), root.appendingPathComponent(path)]
        // Not `standardizedFileURL`, which takes /private off a path the list of files has with it.
        return places.map(\.standardized).first { fits($0.path) && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The same, but only for what is in the project or beside the document, wherever links in the
    /// file system lead. The page asks for these by itself, as it is drawn: what a file names must
    /// not make omux reach into the rest of the disk.
    nonisolated static func ownTarget(_ path: String, in document: URL, root: URL) -> URL? {
        let folders = [root, document.deletingLastPathComponent()].map(\.standardized.path), real = folders.map(FolderFiles.real)
        func inside(_ path: String, _ folders: [String]) -> Bool { folders.contains { path.hasPrefix($0 == "/" ? $0 : $0 + "/") } }
        // By its name first: whether something is there is asked only of what would be the project's.
        guard let target = target(path, in: document, root: root, where: { inside($0, folders + real) }) else { return nil }
        let place = FolderFiles.real(target.path)
        return inside(place, real) ? URL(fileURLWithPath: place) : nil
    }

    /// The kinds of pictures a page shows. They are taken apart there, in a process that is locked in.
    nonisolated static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "avif", "heic", "heif", "bmp", "ico", "tiff", "tif"]

    /// A picture the document shows, of no more than `most` bytes.
    nonisolated static func picture(_ path: String, in document: URL, root: URL, most: Int = 40_000_000) -> (data: Data, type: String)? {
        guard let file = ownTarget(path, in: document, root: root), pictures.contains(file.pathExtension.lowercased()),
              let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, values.fileSize ?? .max < min(most, 40_000_000),
              let data = try? Data(contentsOf: file) else { return nil }
        return (data, type)
    }
}

extension MarkdownReader: WKScriptMessageHandler {
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                // Also after the page has been loaded again: it starts empty then.
                (ready, drawing) = (true, false)
                shown = nil
                shownLook = ""
                if !selection.isEmpty { selection = "" }
                dress()
                draw()
            case "outline":
                headings = (body["headings"] as? [[String: Any]] ?? []).compactMap {
                    guard let level = $0["level"] as? Int, let text = $0["text"] as? String else { return nil }
                    return Heading(level: level, text: text)
                }
            case "selection":
                selection = body["text"] as? String ?? ""
            case "place":
                if let path = body["path"] as? String, let line = body["line"] as? Double, line.isFinite { FileDocument.places[path] = line }
            case "path":
                if let path = body["path"] as? String { follow(path, heading: body["hash"] as? String ?? "", line: body["line"] as? Int ?? 0) }
            case "files":
                guard let asked = body["paths"] as? [String], let url else { return }
                let root = root
                Task {
                    let there = await Task.detached { asked.filter { Self.ownTarget($0, in: url, root: root) != nil } }.value
                    run("doc.files(\(Self.json(["path": url.path, "asked": asked, "there": there])))")
                }
            case "menu":
                view?.onFile = body["file"] as? Bool == true
            case "copy":
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
            default:
                break
            }
        }
    }
}

extension MarkdownReader: WKNavigationDelegate {
    /// The page itself, and nothing it links to: that opens in the browser.
    nonisolated func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                             decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        MainActor.assumeIsolated {
            let url = action.request.url
            // A link to a file or a heading, followed by the menu's Open Link or the middle button: its
            // address is only the page's own.
            if action.navigationType == .linkActivated, url?.isFileURL == true { run("doc.follow()"); return decisionHandler(.cancel) }
            if let url, ["http", "https", "mailto"].contains(url.scheme ?? ""), action.navigationType == .linkActivated { Store.shared.openLink(url, in: nil) }
            decisionHandler(url?.isFileURL == true && url?.lastPathComponent == "document.html" ? .allow : .cancel)
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            ready = false
            shown = nil
            (webView as? PageWebView)?.startOver()
        }
    }
}

extension MarkdownReader: WKURLSchemeHandler {
    nonisolated func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        MainActor.assumeIsolated {
            guard let address = task.request.url, let document = url else { return task.didFailWithError(URLError(.badURL)) }
            let path = address.absoluteString.dropFirst("omux-picture://file/".count).prefix { $0 != "?" }.removingPercentEncoding ?? ""
            let id = ObjectIdentifier(task), root = root
            loading.insert(id)
            let before = reading
            reading = Task {
                await before?.value
                guard loading.contains(id) else { return }
                let most = left
                let picture = await Task.detached { Self.picture(path, in: document, root: root, most: most) }.value
                guard loading.remove(id) != nil else { return }
                left -= picture?.data.count ?? 0
                guard let picture, let response = HTTPURLResponse(url: address, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": picture.type, "Content-Length": "\(picture.data.count)", "Cache-Control": "no-store",
                ]) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
                task.didReceive(response)
                task.didReceive(picture.data)
                task.didFinish()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        MainActor.assumeIsolated { _ = loading.remove(ObjectIdentifier(task)) }
    }
}

/// A page that is part of the window, not a website: its menu keeps to text and links.
class PageWebView: WKWebView {
    /// Its menu is opened on a link to a file, which has no address to copy.
    var onFile = false
    private var start: (page: URL, folder: URL)?
    private var ended = Date.distantPast

    override func loadFileURL(_ page: URL, allowingReadAccessTo folder: URL) -> WKNavigation? {
        start = (page, folder)
        return super.loadFileURL(page, allowingReadAccessTo: folder)
    }

    /// macOS ends a page's process when memory runs short. The page is loaded again at once, and
    /// after a while when it goes on ending. Its owner then draws it anew.
    func startOver() {
        let wait = ended.timeIntervalSinceNow > -30 ? 10.0 : 0
        ended = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            // Not `reload`, which does nothing for a page that ended before it was first there.
            if let self, let start { _ = loadFileURL(start.page, allowingReadAccessTo: start.folder) }
        }
    }

    /// Seconds a page may take to answer. The tests have less of it.
    static var patience = 15.0

    /// Whether the page answers in time, without taking 2 GB of memory meanwhile.
    func answers() async -> Bool {
        var answered = false
        evaluateJavaScript("0") { _, _ in answered = true }
        for _ in 0..<Int(Self.patience * 10) where !answered {
            if memory > 2_000_000_000 { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return answered
    }

    /// Ends the page's process, however busy it is: it would go on even after the page is gone.
    func end() {
        if let process { kill(process, SIGKILL) }
    }

    private var process: pid_t? {
        let key = "_webProcessIdentifier"
        guard responds(to: Selector(key)), let id = (value(forKey: key) as? NSNumber)?.int32Value, id > 0 else { return nil }
        return id
    }
    private var memory: UInt64 {
        var use = rusage_info_v4()
        guard let process else { return 0 }
        let told = withUnsafeMutablePointer(to: &use) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) } }
        return told == 0 ? use.ri_phys_footprint : 0
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let foreign = ["Reload", "GoBack", "GoForward", "OpenLinkInNewWindow", "DownloadLinkedFile", "OpenImageInNewWindow", "DownloadImage", "OpenFrameInNewWindow", "CopyLinkWithHighlight"]
            + (onFile ? ["CopyLink", "ShareMenu"] : [])
        menu.items.removeAll { item in foreign.contains { item.identifier?.rawValue == "WKMenuItemIdentifier" + $0 } }
        // A line that has lost what was above or below it.
        while let edge = menu.items.first(where: { !$0.isHidden }), edge.isSeparatorItem { menu.removeItem(edge) }
        while let edge = menu.items.last(where: { !$0.isHidden }), edge.isSeparatorItem { menu.removeItem(edge) }
        super.willOpenMenu(menu, with: event)
    }
}
