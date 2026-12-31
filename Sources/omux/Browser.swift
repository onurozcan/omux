import AppKit
import SwiftUI
import WebKit

/// One session's embedded browser. The web view outlives tab switches, like terminals.
@MainActor
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let tabID: UUID
    let webView: WKWebView
    @Published var address = ""
    @Published private(set) var currentURL: URL?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var picking = false
    @Published private(set) var error: String?
    /// A short confirmation after an element was sent to the prompt.
    @Published var notice: String?
    private var observations: [NSKeyValueObservation] = []
    /// The address whose load failed, for Try Again: WebKit puts its url back to the last page.
    private var failedURL: URL?

    init(tabID: UUID) {
        self.tabID = tabID
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // A page opens another only on a click: it takes this one's place.
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakMessageHandler(self), name: "omuxPick")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        observations = [
            webView.observe(\.canGoBack) { [weak self] view, _ in DispatchQueue.main.async { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in DispatchQueue.main.async { self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in DispatchQueue.main.async { self?.isLoading = view.isLoading } },
            webView.observe(\.url) { [weak self] view, _ in
                DispatchQueue.main.async {
                    guard let self, let url = view.url else { return }
                    self.currentURL = url
                    self.address = url.absoluteString
                }
            },
        ]
    }

    /// Loads typed text; a bare "localhost:3000" or host gets http://.
    func load(_ text: String) {
        var raw = text.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return }
        if !raw.contains("://") { raw = "http://" + raw }
        guard let url = URL(string: raw) else { error = "That isn't a valid address."; return }
        error = nil
        silenced = nil
        address = raw
        webView.load(URLRequest(url: url))
    }

    /// Shows a local page; `folder` (the page's own, or the project's) is what it may read.
    func load(file url: URL, within folder: URL) {
        error = nil
        silenced = nil
        address = url.absoluteString
        webView.loadFileURL(url, allowingReadAccessTo: folder)
    }

    func reload(pastCache: Bool = false) {
        silenced = nil
        if error != nil, let failedURL {
            load(failedURL.absoluteString)
        } else if webView.url == nil {
            // Nothing has come yet, as when the first page was stopped: WebKit has nothing to reload.
            load(address)
        } else if pastCache { webView.reloadFromOrigin() } else { webView.reload() }
    }

    /// Takes ⌘R, and ⇧⌘R past the cache, for the page that has the keyboard. The menu has the
    /// same keys for the session, so this is called before it, from the app's key monitor.
    static func handle(_ event: NSEvent, in sessions: some Sequence<BrowserSession>) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard event.charactersIgnoringModifiers?.lowercased() == "r", flags == .command || flags == [.command, .shift],
              let focused = event.window?.firstResponder as? NSView,
              let session = sessions.first(where: { focused.isDescendant(of: $0.webView) }) else { return false }
        session.reload(pastCache: flags != .command)
        return true
    }

    func close() {
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "omuxPick")
    }

    // MARK: For the session's agent

    private var collectsErrors = false
    /// How many calls of the agent are reading the page: it waits for them, and nobody looks. A
    /// dialog of the page that is still open would hold them up, so it is closed.
    private var reading = 0 { didSet { if reading > 0 { closeDialog?() } } }

    /// From the next load on, local pages keep the errors their scripts run into, for the agent
    /// that works on them. Pages of the web are left as they are.
    func collectErrors() {
        guard !collectsErrors else { return }
        collectsErrors = true
        webView.configuration.userContentController.addUserScript(
            WKUserScript(source: Self.errorScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// Waits for the page to load, at most 15 seconds, and a moment for its scripts to draw it.
    func settle() async throws {
        reading += 1
        defer { reading -= 1 }
        try await Task.sleep(for: .milliseconds(200))
        for _ in 0..<74 where webView.isLoading && error == nil { try await Task.sleep(for: .milliseconds(200)) }
        try await Task.sleep(for: .milliseconds(600))
    }

    /// The page's title, visible text and script errors.
    func contents(limit: Int) async -> [String: Any] {
        reading += 1
        defer { reading -= 1 }
        let script = """
        const text = document.body ? document.body.innerText : '';
        const errors = Array.isArray(window.__omuxErrors) ? window.__omuxErrors : [];
        return { title: String(document.title).slice(0, 300), text: text.slice(0, limit), truncated: text.length > limit,
                 errors: errors.slice(-20).map((e) => String(e).slice(0, 500)) };
        """
        let value = try? await webView.callAsyncJavaScript(script, arguments: ["limit": limit], contentWorld: .page)
        guard let page = value as? [String: Any] else { return ["title": webView.title ?? "", "text": "", "truncated": false] }
        // The page wrote this: only what was asked for, and only as the kinds it should be.
        return ["title": page["title"] as? String ?? "", "text": String((page["text"] as? String ?? "").prefix(limit)),
                "truncated": page["truncated"] as? Bool ?? false,
                "errors": (page["errors"] as? [Any] ?? []).prefix(20).compactMap { ($0 as? String).map { String($0.prefix(500)) } }]
    }

    /// The visible part of the page as a JPEG.
    func picture() async -> Data? {
        reading += 1
        defer { reading -= 1 }
        // A browser that was never on screen has no size yet.
        if webView.bounds.width < 50 || webView.bounds.height < 50 {
            webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
            try? await Task.sleep(for: .milliseconds(300))
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: min(1280, Double(webView.bounds.width)))
        guard let image = try? await webView.takeSnapshot(configuration: config),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }

    private static let errorScript = #"""
    (function () {
      const host = location.hostname;
      if (location.protocol !== 'file:' && !['localhost', '127.0.0.1', '[::1]'].includes(host) && !host.endsWith('.localhost')) return;
      const errors = [];
      Object.defineProperty(window, '__omuxErrors', { value: errors });
      const add = (text) => { errors.push(String(text).slice(0, 500)); if (errors.length > 50) errors.shift(); };
      window.addEventListener('error', (e) => {
        const from = e.target;
        if (from && from !== window && (from.src || from.href)) add('Could not load ' + (from.src || from.href));
        // WebKit keeps the details of a script in a file to itself.
        else if (location.protocol === 'file:' && !e.filename) add('A script on this page failed. Serve the page from localhost to see why.');
        else add((e.message || 'Error') + (e.filename ? ' (' + e.filename + ':' + e.lineno + ')' : ''));
      }, true);
      window.addEventListener('unhandledrejection', (e) => add('Unhandled rejection: ' + (e.reason && e.reason.message || e.reason)));
      const print = console.error;
      console.error = function (...args) { add(args.map((a) => a && a.message || String(a)).join(' ')); return print.apply(this, args); };
    })();
    """#

    // MARK: Element picker

    func togglePick() {
        if picking {
            webView.evaluateJavaScript("window.__omuxPick && window.__omuxPick.stop()")
            picking = false
        } else {
            guard currentURL != nil else { return }
            notice = nil
            picking = true
            webView.evaluateJavaScript(Self.pickScript) { [weak self] _, error in
                if error != nil { DispatchQueue.main.async { self?.picking = false } }
            }
            webView.window?.makeFirstResponder(webView)
        }
    }

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // WebKit delivers script messages on the main thread.
        MainActor.assumeIsolated {
            // Any page can post to the handler: take a pick only while the user is picking,
            // and only from the page itself, not a frame inside it.
            guard picking, message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            received(body)
        }
    }

    private func received(_ body: [String: Any]) {
        picking = false
        guard body["cancel"] == nil else { return }
        // Typed into the terminal, and the page wrote them: no control characters.
        let selector = CheckLog.plain(body["selector"] as? String ?? "element")
        let html = body["html"] as? String ?? ""
        let css = body["css"] as? String ?? ""
        let page = CheckLog.plain(body["url"] as? String ?? address)
        let rect = CGRect(x: body["x"] as? Double ?? 0, y: body["y"] as? Double ?? 0,
                          width: body["width"] as? Double ?? 0, height: body["height"] as? Double ?? 0)
            .intersection(webView.bounds)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("omux-picks", isDirectory: true)
            .appendingPathComponent(String(Int(Date().timeIntervalSince1970 * 1000)), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let htmlURL = folder.appendingPathComponent("element.html")
        let source = "<!-- Picked in omux from \(page) -->\n<!-- Selector: \(selector) -->\n<!-- Computed styles:\n\(css)\n-->\n\(html)\n"
        try? source.write(to: htmlURL, atomically: true, encoding: .utf8)

        let finish: (URL?) -> Void = { [weak self] imageURL in
            guard let self else { return }
            var text = "The \(selector) element on \(page): HTML and computed styles in \(htmlURL.path)"
            if let imageURL { text += ", screenshot at \(imageURL.path)" }
            let added = Store.shared.draft(text + ". ", to: self.tabID)
            self.notice = added ? "Added \(selector) to the message" : "Start the session’s agent to add \(selector) to a message"
        }
        guard rect.width >= 1, rect.height >= 1 else { finish(nil); return }
        let config = WKSnapshotConfiguration()
        config.rect = rect
        webView.takeSnapshot(with: config) { image, _ in
            DispatchQueue.main.async {
                guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { finish(nil); return }
                let imageURL = folder.appendingPathComponent("element.png")
                finish((try? png.write(to: imageURL)) == nil ? nil : imageURL)
            }
        }
    }

    // MARK: Navigation

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        DispatchQueue.main.async { self.error = nil; self.picking = false }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async {
            self.failedURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
            self.failed(error as NSError)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DispatchQueue.main.async { self.failed(error as NSError) }
    }

    /// Opens an address outside omux.
    var openOutside: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private func failed(_ error: NSError) {
        // Stopped, or another page asked for meanwhile: the page stays as far as it was loaded.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        // A download, or a kind of file that isn't shown here.
        if error.domain == "WebKitErrorDomain", error.code == 102, handOver(failedURL) { return }
        self.error = error.localizedDescription
    }

    /// A link marked as a download is one before anything is asked for: no page fails to load.
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.cancel { _ in }
        _ = handOver(navigationAction.request.url)
    }

    /// The default browser takes what can't be shown here, unless an agent came upon it.
    private func handOver(_ url: URL?) -> Bool {
        guard reading == 0, let url, ["http", "https"].contains(url.scheme) else { return false }
        openOutside(url)
        return true
    }

    // MARK: What a page asks for

    /// The host whose dialogs the user has had enough of, until they load a page again.
    private var silenced: String?
    /// Closes the dialog that is open.
    private var closeDialog: (() -> Void)?

    /// There are no tabs here: a link for a new one opens in this one's place.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if ["http", "https", "file"].contains(action.request.url?.scheme) { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        guard let window = webView.window else { return completionHandler(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable () -> Void) {
        ask(message, from: frame, buttons: ["OK"]) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        ask(message, from: frame, buttons: ["OK", "Cancel"], done: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        let field = NSTextField(string: defaultText ?? "")
        field.frame.size = NSSize(width: 230, height: 22)
        ask(prompt, from: frame, buttons: ["OK", "Cancel"], field: field) { completionHandler($0 ? field.stringValue : nil) }
    }

    /// Shows a page's dialog over the window. Without a window nobody would see it, and an agent
    /// that reads the page would wait for it: both get the answer of a closed dialog.
    private func ask(_ text: String, from frame: WKFrameInfo, buttons: [String], field: NSTextField? = nil,
                     done: @escaping @MainActor (Bool) -> Void) {
        let host = frame.securityOrigin.host
        guard let window = webView.window, reading == 0, silenced != host else { return done(false) }
        let alert = NSAlert()
        alert.messageText = host.isEmpty ? "This page says" : "\(host) says"
        alert.informativeText = String(text.prefix(2000))
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        // A page can ask without end, and the window waits for every answer.
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't show more from this page"
        closeDialog = { window.endSheet(alert.window, returnCode: .cancel) }
        alert.beginSheetModal(for: window) { [weak self] answer in
            self?.closeDialog = nil
            if alert.suppressionButton?.state == .on { self?.silenced = host }
            done(answer == .alertFirstButtonReturn)
        }
    }

    /// Highlights the element under the pointer; a click posts its selector, HTML, the
    /// styles that matter and its box. Escape cancels.
    private static let pickScript = #"""
    (function () {
      if (window.__omuxPick) window.__omuxPick.stop();
      const box = document.createElement('div');
      const tag = document.createElement('div');
      box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:2px solid #22d3ee;background:rgba(34,211,238,0.12);border-radius:2px;display:none';
      tag.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;background:#22d3ee;color:#0b0b0f;font:11px ui-monospace,Menlo,monospace;padding:2px 6px;border-radius:3px;display:none';
      document.documentElement.append(box, tag);
      const name = (el) => {
        let s = el.tagName.toLowerCase();
        if (el.id) s += '#' + el.id;
        const cls = [...el.classList].filter((c) => !c.includes(':')).slice(0, 3);
        if (cls.length) s += '.' + cls.join('.');
        return s;
      };
      const path = (el) => {
        const parts = [];
        for (let n = el; n && n.nodeType === 1 && parts.length < 4; n = n.parentElement) {
          if ((n === document.body || n === document.documentElement) && parts.length) break;
          parts.unshift(name(n));
          if (n.id) break;
        }
        return parts.join(' > ');
      };
      let current = null;
      const move = (e) => {
        const el = e.target;
        if (!(el instanceof Element)) return;
        current = el;
        const r = el.getBoundingClientRect();
        Object.assign(box.style, { display: 'block', left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
        tag.textContent = name(el) + '  ' + Math.round(r.width) + '×' + Math.round(r.height);
        Object.assign(tag.style, { display: 'block', left: Math.max(0, r.left) + 'px', top: Math.max(0, r.top - 20) + 'px' });
      };
      const PROPS = ['display', 'position', 'box-sizing', 'width', 'height', 'margin', 'padding', 'border', 'border-radius',
        'background-color', 'background-image', 'color', 'font-family', 'font-size', 'font-weight', 'line-height',
        'letter-spacing', 'text-align', 'gap', 'flex-direction', 'justify-content', 'align-items',
        'grid-template-columns', 'box-shadow', 'opacity', 'overflow'];
      const pick = (e) => {
        e.preventDefault();
        e.stopPropagation();
        const el = current || e.target;
        const cs = getComputedStyle(el);
        const css = PROPS.map((p) => p + ': ' + cs.getPropertyValue(p))
          .filter((l) => !/: (normal|none|auto|0px|static|visible|)$/.test(l)).join(';\n');
        const r = el.getBoundingClientRect();
        stop();
        window.webkit.messageHandlers.omuxPick.postMessage({
          selector: path(el), html: el.outerHTML.slice(0, 30000), css, url: location.href,
          x: r.left, y: r.top, width: r.width, height: r.height });
      };
      const block = (e) => { e.preventDefault(); e.stopPropagation(); };
      const key = (e) => {
        if (e.key !== 'Escape') return;
        stop();
        window.webkit.messageHandlers.omuxPick.postMessage({ cancel: true });
      };
      function stop() {
        document.removeEventListener('mousemove', move, true);
        document.removeEventListener('click', pick, true);
        document.removeEventListener('mousedown', block, true);
        document.removeEventListener('mouseup', block, true);
        document.removeEventListener('keydown', key, true);
        box.remove();
        tag.remove();
        window.__omuxPick = null;
      }
      document.addEventListener('mousemove', move, true);
      document.addEventListener('click', pick, true);
      document.addEventListener('mousedown', block, true);
      document.addEventListener('mouseup', block, true);
      document.addEventListener('keydown', key, true);
      window.__omuxPick = { stop };
    })();
    """#
}

/// WKUserContentController keeps its handlers alive; this breaks the cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

// MARK: - Panel

struct BrowserPanel: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: BrowserSession
    let theme: Theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { session.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!session.canGoBack)
                    .named("Back")
                Button { session.webView.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!session.canGoForward)
                    .named("Forward")
                // The address, with what kind of page it is on the left and reload on the right.
                HStack(spacing: 6) {
                    Image(systemName: addressIcon)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                    TextField("Enter an address", text: $session.address)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .onSubmit { session.load(session.address) }
                    if session.isLoading { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 12, height: 12) }
                    Button {
                        if session.isLoading { session.webView.stopLoading() } else { session.reload() }
                    } label: { Image(systemName: session.isLoading ? "xmark" : "arrow.clockwise").font(.system(size: 10, weight: .medium)) }
                        .buttonStyle(.plain)
                        .disabled(session.currentURL == nil && !session.isLoading)
                        .named(session.isLoading ? "Stop" : "Reload")
                }
                .fieldBox()
                .padding(.horizontal, 4)
                Button { session.togglePick() } label: {
                    Image(systemName: "scope")
                        .foregroundStyle(session.picking ? Color.accent : Color.secondary)
                }
                .disabled(session.currentURL == nil)
                .named("Pick an element to send to this session")
                Button { if let url = session.currentURL { NSWorkspace.shared.open(url) } } label: {
                    Image(systemName: "arrow.up.forward.square")
                }
                .disabled(session.currentURL == nil)
                .named("Open in default browser")
            }
            .buttonStyle(IconButtonStyle(size: 24))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 38)
            .overlay(alignment: .bottom) { Hairline() }

            if session.picking {
                Text("Click an element to add it to the session prompt. Esc cancels.")
                    .font(.caption)
                    .foregroundStyle(Color.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accent.opacity(0.1))
            }

            ZStack {
                WebViewHost(webView: session.webView)
                    .padding(.leading, RightPanel.gutter)
                    .opacity(session.currentURL == nil ? 0 : 1)
                if let error = session.error {
                    message(title: "Couldn't load the page", detail: error, retry: true)
                } else if session.currentURL == nil {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let target = store.promptTarget, let url = session.currentURL,
               ["http", "https"].contains(url.scheme ?? "") {
                AddContextButton(target: target, title: "Add page link to prompt",
                                 context: PromptContext(id: url.absoluteString, label: url.host ?? "Page", body: url.absoluteString))
            }
            if let notice = session.notice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").foregroundStyle(Color.accent)
                    Text(notice).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { session.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss")
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(theme.surface)
            }
        }
        .background(theme.surface)
        .onAppear { store.scanMentionedServers(); openMentionedServer() }
        // Only while there is no page yet: afterwards nothing here asks for them.
        .onReceive(Timer.publish(every: 4, on: .main, in: .common).autoconnect()) { _ in
            if session.currentURL == nil { store.scanMentionedServers() }
        }
        .onChange(of: store.mentionedURLs) { _, _ in openMentionedServer() }
    }

    /// A house for this Mac's own servers, a lock for https, a page for a file, a globe otherwise.
    private var addressIcon: String {
        guard let url = session.currentURL else { return "globe" }
        if url.isFileURL { return "doc" }
        if let host = url.host, host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost") { return "house" }
        return url.scheme == "https" ? "lock.fill" : "globe"
    }

    /// The first time the panel shows, it opens the server the session printed last.
    private func openMentionedServer() {
        guard session.currentURL == nil, session.address.isEmpty, let url = store.mentionedURLs.last else { return }
        session.load(url)
    }

    private var emptyState: some View {
        EmptyState(icon: "globe", title: "No page open",
                   detail: store.mentionedURLs.isEmpty
                       ? "Type an address above. Local servers this session prints, like localhost:3000, open here by themselves."
                       : "Servers in this session's output:") {
            ForEach(store.mentionedURLs.suffix(5).reversed(), id: \.self) { url in
                Button(url) { session.load(url) }.buttonStyle(.link)
            }
        }
    }

    private func message(title: String, detail: String, retry: Bool) -> some View {
        EmptyState(icon: "exclamationmark.triangle", title: title, detail: detail) {
            if retry { Button("Try Again") { session.reload() }.controlSize(.small).padding(.top, 4) }
        }
        .background(theme.surface)
    }
}

/// Hosts a session's long-lived web view, reparenting it like TerminalHost.
struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}
