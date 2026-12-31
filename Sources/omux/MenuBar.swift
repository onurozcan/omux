import AppKit
import Combine
import OmuxCore
import SwiftUI

// omux in the menu bar: how many sessions wait, and under it what they ask, what is at work and a
// box to start something. All without leaving the app the user is in.

@MainActor
final class MenuBar: NSObject, NSWindowDelegate {
    static let shared = MenuBar()

    private var item: NSStatusItem?
    private var panel: MenuBarPanel?
    private var watching: AnyCancellable?
    private var outside: Any?
    private var waiting = -1
    private var closedAt = Date.distantPast

    /// On unless it was switched off.
    static var wanted: Bool { UserDefaults.standard.object(forKey: Prefs.menuBar) as? Bool ?? true }

    var isOpen: Bool { panel?.isVisible == true }

    /// Puts it up or takes it down, as Settings has it.
    func apply() {
        guard Self.wanted else {
            close()
            watching = nil
            item.map(NSStatusBar.system.removeStatusItem)
            item = nil
            return
        }
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.mark
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(pressed)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        self.item = item
        waiting = -1
        count()
        watching = Store.shared.objectWillChange.debounce(for: .milliseconds(80), scheduler: RunLoop.main).sink { [weak self] _ in self?.count() }
    }

    /// The ring of omux's icon, in the colour of the menu bar.
    private static let mark: NSImage = {
        let image = NSImage(size: NSSize(width: 17, height: 17), flipped: false) { frame in
            let ring = NSBezierPath(ovalIn: frame.insetBy(dx: 3.1, dy: 3.1))
            ring.lineWidth = 3
            NSColor.black.setStroke()
            ring.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    private func count() {
        let store = Store.shared, now = store.allTabs.count { store.runtime[$0.tab.id]?.needsDecision == true }
        guard now != waiting, let button = item?.button else { return }
        waiting = now
        button.attributedTitle = now == 0 ? NSAttributedString() : Self.badge(now)
        let words = now == 0 ? "omux" : "omux, \(now) session\(now == 1 ? " needs" : "s need") you"
        button.toolTip = words
        button.setAccessibilityLabel(words)
    }

    private static func badge(_ count: Int) -> NSAttributedString {
        let words = NSAttributedString(string: "\(count)", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor(srgbRed: 0.106, green: 0.071, blue: 0.016, alpha: 1)])
        let size = NSSize(width: max(15, ceil(words.size().width) + 8), height: 15)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { frame in
            NSColor(srgbRed: 0.961, green: 0.62, blue: 0.043, alpha: 1).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 7.5, yRadius: 7.5).fill()
            words.draw(at: NSPoint(x: (frame.width - words.size().width) / 2, y: (frame.height - words.size().height) / 2))
            return true
        }
        attachment.bounds = NSRect(x: 0, y: -3, width: size.width, height: size.height)
        let title = NSMutableAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 5)])
        title.append(NSAttributedString(attachment: attachment))
        return title
    }

    @objc private func pressed() {
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true { return menu() }
        toggle()
    }

    private func menu() {
        close()
        let menu = NSMenu()
        for (title, action) in [("Open omux", #selector(openWindow)), ("Hide from the Menu Bar", #selector(hide))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        guard let button = item?.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 5), in: button)
    }

    @objc private func openWindow() {
        NSApp.activate()
        AppDelegate.showMainWindow()
    }

    @objc private func hide() {
        UserDefaults.standard.set(false, forKey: Prefs.menuBar)
        apply()
    }

    func toggle() {
        // The click on the mark took the keyboard from the panel first, which closed it.
        if isOpen || Date().timeIntervalSince(closedAt) < 0.25 { close() } else { open() }
    }

    func open() {
        guard !isOpen, let button = item?.button, let bar = button.window else { return }
        let place = bar.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (bar.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let panel = MenuBarPanel(under: place, on: screen)
        panel.delegate = self
        panel.appearance = NSAppearance(named: Theme.current.isLight ? .aqua : .darkAqua)
        let list = MenuBarList(most: max(260, min(640, screen.height - 160))) { [weak panel] in panel?.fit(height: $0) }
        panel.contentView = NSHostingView(rootView: list.environmentObject(Store.shared))
        self.panel = panel
        button.highlight(true)
        // It takes the keyboard without bringing omux and its window to the front.
        panel.makeKeyAndOrderFront(nil)
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        closedAt = Date()
        outside.map(NSEvent.removeMonitor)
        outside = nil
        item?.button?.highlight(false)
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // A card's own popover or menu takes the keyboard for a moment.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow else { return }
            if let key = NSApp.keyWindow, key.parent === panel || panel.childWindows?.contains(key) == true { return }
            self.close()
        }
    }
}

/// Under its mark, as wide as a card needs and as high as what is in it.
private final class MenuBarPanel: NSPanel {
    static let width: CGFloat = 392
    private let top: CGFloat

    init(under mark: NSRect, on screen: NSRect) {
        top = mark.minY - 5
        let left = min(max(mark.midX - Self.width / 2, screen.minX + 8), screen.maxX - Self.width - 8)
        super.init(contentRect: NSRect(x: left, y: top - 120, width: Self.width, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        title = "omux"
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { MenuBar.shared.close() }
    override func performClose(_ sender: Any?) { MenuBar.shared.close() }

    /// It hangs from the menu bar: only its lower edge moves.
    func fit(height: CGFloat) {
        guard height > 0, abs(frame.height - height) > 0.5 else { return }
        setFrame(NSRect(x: frame.minX, y: top - height, width: Self.width, height: height), display: true)
        invalidateShadow()
    }
}

struct MenuBarList: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var feed = HomeFeed.shared
    /// The most height its sessions take before they scroll.
    let most: CGFloat
    let resized: (CGFloat) -> Void
    @State private var height: CGFloat = 0

    /// What waits, the longest first, and what is at work or was done last.
    static func listing(in store: Store, feed: HomeFeed) -> (waiting: [UUID], others: [UUID]) {
        var waiting: [UUID] = [], working: [UUID] = [], fresh: [UUID] = []
        for (tab, _) in store.allTabs {
            guard let rt = store.runtime[tab.id] else { continue }
            if rt.needsDecision || rt.awaitsPermission { waiting.append(tab.id) }
            else if rt.shownState == .working || feed.sent[tab.id]?.underway == true { working.append(tab.id) }
            else if store.transcriptProvider(of: tab).isAgent, rt.hasNews || rt.shownState == .error { fresh.append(tab.id) }
        }
        func at(_ id: UUID) -> Date { feed.date(of: id) ?? store.runtime[id]?.lastActivity ?? .distantPast }
        // Nothing new: what was done last is where to go on.
        let latest = store.allTabs.map(\.tab.id).filter { id in
            store.runtime[id]?.shownState == .done && !waiting.contains(id) && !working.contains(id) && !fresh.contains(id)
        }.sorted { at($0) > at($1) }.prefix(max(0, 3 - working.count - fresh.count))
        return (waiting.sorted { at($0) < at($1) }, working.sorted { at($0) > at($1) } + fresh.sorted { at($0) > at($1) } + latest)
    }

    var body: some View {
        let (waiting, others) = Self.listing(in: store, feed: feed)
        VStack(spacing: 0) {
            if waiting.isEmpty, others.isEmpty {
                Text("Nothing is running.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 3)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(waiting, id: \.self) { MenuBarCard(id: $0) }
                        ForEach(others, id: \.self) { MenuBarRow(id: $0) }
                    }
                    .padding(8)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(most, height))
            }
            MenuBarBox()
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: MenuBarPanel.width)
        .background(WorkspaceStyle.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WorkspaceStyle.stroke))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .tint(WorkspaceStyle.accent)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        .task {
            HomeFeed.shared.catchUp(in: store)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                HomeFeed.shared.follow(in: store)
            }
        }
    }
}

/// What a session asks: in short where one click answers it, otherwise with its whole card.
private struct MenuBarCard: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var codex = CodexManager.shared
    let id: UUID
    /// The whole card was asked for, or an answer came too late for what is asked by now.
    @State private var whole = false

    var body: some View {
        WithRuntime(id) { rt in
            if let tab = store.tab(id), let group = store.group(containing: id) {
                if rt.provider == .claude {
                    let link = ClaudeHooks.shared.link(id)
                    // Its request stays while the answer is on the way.
                    ClaudeAsks(link: link) { shown in
                        card(tab, group, rt, rt.awaitsPermission ? shown.map { .permission(.claudeCode($0)) } ?? store.asks(id) : store.asks(id), sending: link.answered != nil)
                    }
                } else { card(tab, group, rt, store.asks(id)) }
            }
        }
    }

    @ViewBuilder private func card(_ tab: TabItem, _ group: TabGroup, _ rt: TabRuntime, _ asks: Notifier.Question?, sending: Bool = false) -> some View {
        let short = asks.flatMap { whole || $0.buttons.isEmpty ? nil : $0 }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                StatusDot(color: Palette.needs, pulsing: false, size: 7)
                Text(tab.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).lineLimit(1)
                Text(group.name).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
                Spacer(minLength: 6)
                SessionAge(date: HomeFeed.shared.date(of: id))
            }
            .padding(.horizontal, 12).frame(height: 30)
            .contentShape(Rectangle())
            .onTapGesture { store.reveal(id) }
            .help("Open " + tab.name)
            .rowName { store.reveal(id) }
            if let short {
                MenuBarAnswer(id: id, session: tab.name, asks: short, sending: sending) { whole = true }
            } else {
                HomeCard(tab: tab, provider: store.transcriptProvider(of: tab), runtime: rt, store: store).padding(.horizontal, -12)
            }
        }
        .background { if short != nil { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WorkspaceStyle.paper) } }
        .overlay { if short != nil { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WorkspaceStyle.stroke) } }
        .padding(.bottom, 6)
    }
}

/// The question in a few words, and its answers as buttons.
private struct MenuBarAnswer: View {
    @EnvironmentObject private var store: Store
    let id: UUID
    let session: String
    let asks: Notifier.Question
    let sending: Bool
    let whole: () -> Void
    /// It has just come up, maybe under the pointer: a click meant for another one answers nothing.
    @State private var settled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch asks {
            case .permission(let request):
                SessionLineView.text(request.wish.words, WorkspaceStyle.muted, code: request.wish.code, size: 12)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    more("All choices")
                    Button(request.denial ?? "Deny") { act { store.answerPermission(id, request: request, choice: .deny) } }
                        .buttonStyle(PromptButtonStyle(.secondary, .card)).accessibilityLabel("Deny for " + session)
                    Button(sending ? "Sending…" : request.approval ?? "Allow once") { act { store.answerPermission(id, request: request, choice: .allow) } }
                        .buttonStyle(PromptButtonStyle(.primary, .card)).accessibilityLabel("Allow once for " + session)
                }
            case .choices(let input):
                MenuBarChoices(input: input) { index, prompt in act { store.answer(input, with: index, for: prompt, in: id) } } more: { more("The whole question") }
            }
        }
        .disabled(sending)
        .padding(.horizontal, 12).padding(.top, 1).padding(.bottom, 12)
        .task(id: key) {
            settled = false
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            settled = true
        }
    }

    private var key: AnyHashable {
        switch asks {
        case .permission(let request): request.reviewID
        case .choices(let input): ObjectIdentifier(input)
        }
    }

    private func more(_ name: String) -> some View {
        Button(action: whole) { Image(systemName: "ellipsis") }.buttonStyle(PromptButtonStyle(.ghost, .card)).named(name)
    }

    /// An answer that isn't taken any more shows what is asked now.
    private func act(_ answer: () -> Bool) { if settled, !answer() { whole() } }
}

private struct MenuBarChoices<More: View>: View {
    @ObservedObject var input: AgentQuestions
    let pick: (Int, AgentQuestions.Prompt) -> Void
    @ViewBuilder let more: () -> More

    var body: some View {
        if let prompt = input.prompts.first {
            Text(prompt.question).font(.system(size: 13)).foregroundStyle(WorkspaceStyle.ink).fixedSize(horizontal: false, vertical: true)
            ChoiceRows {
                more()
                ForEach(Array(prompt.choices.enumerated()), id: \.offset) { index, choice in
                    Button(choice.label) { pick(index, prompt) }.buttonStyle(PromptButtonStyle(.secondary, .card)).help(choice.description ?? choice.label)
                }
            }
            .choicesAlongTheEdge().disabled(input.sending)
        }
    }
}

/// A session at work, or done: who it is and what it does or did.
private struct MenuBarRow: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var agents = BackgroundAgents.shared
    let id: UUID
    @State private var hovering = false

    var body: some View {
        WithRuntime(id) { rt in
            if let tab = store.tab(id), let group = store.group(containing: id) {
                let working = agents.list(id, store.transcriptProvider(of: tab)).count { !$0.finished }
                let line = SessionLine(rt, glance: HomeFeed.shared.glances[id], agents: working,
                                       starting: HomeFeed.shared.sent[id]?.underway == true && rt.shownState != .working)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SessionMark(tab: tab, runtime: rt).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(tab.name).font(.system(size: 13, weight: rt.hasNews ? .semibold : .medium)).foregroundStyle(WorkspaceStyle.ink).lineLimit(1)
                            Text(group.name).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
                            Spacer(minLength: 6)
                            SessionAge(date: HomeFeed.shared.date(of: id))
                        }
                        if let line { SessionLineView(line: line) }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(WorkspaceStyle.hover.opacity(hovering ? 1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { store.reveal(id) }
                .onHover { hovering = $0 }
                .rowName { store.reveal(id) }
            }
        }
    }
}

/// Starts an agent in a project, from wherever the user is.
private struct MenuBarBox: View {
    @EnvironmentObject private var store: Store
    /// Its own: what it says about a message stays out of Home's box.
    @StateObject private var draft = HomeDraft()
    /// Kept while the panel is closed.
    @AppStorage("menuBarDraft") private var text = ""
    @State private var focused = true
    private static let id = UUID()

    private var project: TabGroup? {
        guard case .project(let id) = draft.aim(in: store) else { return nil }
        return store.groups.first { $0.id == id }
    }
    private var empty: Bool { text.allSatisfy(\.isWhitespace) }

    var body: some View {
        if let project {
            VStack(alignment: .leading, spacing: 6) {
                if let notice = draft.notice {
                    Text(notice).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted).lineLimit(2).padding(.horizontal, 4)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    Menu {
                        ForEach(WorkspaceSettings.shared.layout.arranged(store.groups)) { group in
                            Button(group.name) { draft.aim = .project(group.id) }
                        }
                    } label: {
                        WorkspaceProjectIcon(name: project.name, image: ProjectIcons.image(named: project.icon), pinned: false, size: 22)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Choose the project").accessibilityLabel("Project: " + project.name)
                    PromptEditor(tabID: Self.id, text: $text, focused: $focused, placeholder: "Start something in \(project.name)…", lines: 1...6) { key in
                        switch key {
                        case .submit, .submitAndAdvance: send()
                        case .escape: MenuBar.shared.close()
                        default: return false
                        }
                        return true
                    }
                    .padding(.top, 4).padding(.bottom, 2)
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(empty ? WorkspaceStyle.faint : WorkspaceStyle.onAccent)
                            .frame(width: 24, height: 24)
                            .background(empty ? Color.primary.opacity(0.08) : WorkspaceStyle.accent, in: Circle())
                    }
                    .buttonStyle(.plain).disabled(empty).named("Start it")
                }
                .padding(.leading, 9).padding(.trailing, 7).padding(.vertical, 7)
                .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? WorkspaceStyle.accent.opacity(0.6) : WorkspaceStyle.stroke))
            }
            .padding(8)
        }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let project else { return }
        // Without its folder it asks for that, in the window.
        if draft.send(words, to: .project(project.id), in: store) != nil { text = "" }
    }
}
