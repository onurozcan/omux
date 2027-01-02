import AppKit
import OmuxCore
import SwiftUI
import UniformTypeIdentifiers

// Home: every session as one conversation. What they ask is answered here, a message goes to any
// project, and the tasks and notes stand beside it. What it knows is in HomeState.swift.

/// Puts Home over the window while it is on show. What is under it keeps its size and its place.
struct HomeLayer: ViewModifier {
    @ObservedObject private var home = HomeState.shared
    let theme: Theme

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!home.shown)
            .accessibilityHidden(home.shown)
            .overlay {
                if home.shown { HomeView(theme: theme).ignoresSafeArea(.container, edges: .top) }
            }
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @AppStorage("railShowNames") private var names = false
    @AppStorage(Prefs.showSidebar) private var sidebar = true
    let theme: Theme

    private static let sideWidth: CGFloat = 304
    /// The strip is as wide as it is beside the sessions, so that nothing moves on the way here.
    private var strip: CGFloat { names && sidebar ? WorkspaceRail.namedWidth : WorkspaceStyle.railWidth }

    var body: some View {
        HStack(spacing: 0) {
            // The strip lies over this edge, so it can open across the page.
            Color.clear.frame(width: strip)
            VStack(spacing: 0) {
                HomeHeader(besideNames: strip > WorkspaceStyle.railWidth)
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        HomeStream()
                        HomeBox()
                    }
                    NoticeStack()
                }
            }
            .frame(maxWidth: .infinity)
            if home.side, !home.narrow { side }
        }
        .overlay(alignment: .trailing) {
            // No room for a column of its own: it lies over the conversation while it is wanted.
            if home.narrow, home.drawer {
                side.background { WorkspaceStyle.background.shadow(color: .black.opacity(0.18), radius: 14, x: -4) }
            }
        }
        .overlay(alignment: .leading) { StandaloneRail(theme: theme, width: strip) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceStyle.background)
        .contentShape(Rectangle())
        .onGeometryChange(for: Bool.self) { [strip] in $0.size.width < strip + 500 + Self.sideWidth } action: { home.narrow = $0 }
        .task {
            HomeFeed.shared.catchUp(in: store)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if NSApp.isActive { HomeFeed.shared.follow(in: store) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in HomeFeed.shared.looked() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            HomeFeed.shared.came()
            HomeFeed.shared.follow(in: store)
        }
    }

    private var side: some View {
        HomeSide(theme: theme)
            .frame(width: Self.sideWidth)
            .background(WorkspaceStyle.background)
            .overlay(alignment: .leading) { WorkspaceStyle.hairline.frame(width: 1) }
    }
}

/// The bar over Home, like the one over a session: how many sessions are in which state, each a
/// list of its own, and the way to any of them.
private struct HomeHeader: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var feed = HomeFeed.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    /// The strip with the projects' names is wider than the window's buttons.
    let besideNames: Bool

    var body: some View {
        let listing = feed.listing(in: store)
        HStack(spacing: 2) {
            Text("Home").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).fixedSize()
                .accessibilityAddTraits(.isHeader).padding(.trailing, 12)
            ForEach(HomeShow.allCases, id: \.self) { show in
                HomeTab(show: show, count: listing.ids(show).count, picked: home.shows == show) { home.shows = show }
            }
            Spacer(minLength: 8)
            QuickSwitchButton().foregroundStyle(WorkspaceStyle.muted)
            if home.narrow || !home.side {
                Button { home.toggleSide() } label: { Image(systemName: "sidebar.trailing") }
                    .buttonStyle(IconButtonStyle(size: 28)).foregroundStyle(WorkspaceStyle.muted).padding(.leading, 6)
                    .named("Show tasks and notes (⌥⌘F)")
            }
        }
        .padding(.horizontal, 16).padding(.leading, besideNames ? 0 : 17)
        .workspaceHeader()
    }
}

private struct HomeTab: View {
    let show: HomeShow
    let count: Int
    let picked: Bool
    let pick: () -> Void
    @State private var hovering = false

    private var color: Color {
        switch show {
        case .all: WorkspaceStyle.muted
        case .needs: Palette.needs
        case .working: Palette.working
        case .new: Palette.done
        }
    }

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 5) {
                Text(show.title).foregroundStyle(picked ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                if count > 0, show != .all { Text("\(count)").monospacedDigit().foregroundStyle(color) }
            }
            .font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: 26)
            .background(WorkspaceStyle.hover.opacity(picked ? 1 : hovering ? 0.5 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityLabel(show.title).accessibilityValue("\(count)").accessibilityAddTraits(picked ? .isSelected : [])
    }
}

// MARK: - The conversation

private struct HomeStream: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var home = HomeState.shared
    @ObservedObject private var feed = HomeFeed.shared
    @ObservedObject private var settings = WorkspaceSettings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 0
    /// The end is in view, and stays there whatever is added above the box.
    @State private var atEnd = true
    @State private var place = Place()

    static let width: CGFloat = 760

    private struct Place: Equatable { var end: CGFloat = 0, content: CGFloat = 0, view: CGFloat = 0 }

    var body: some View {
        let listing = feed.listing(in: store), ids = listing.ids(home.shows)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if ids.isEmpty { empty }
                    ForEach(ids, id: \.self) { id in
                        if home.shows == .all, id == listing.firstNew, let seen = feed.seen { newSince(seen) }
                        if let tab = store.tab(id), let group = store.group(containing: id) {
                            HomeEntry(tab: tab, group: group, glance: feed.glances[id], sent: feed.sent[id], at: feed.date(of: id))
                        }
                    }
                    Color.clear.frame(height: 4).id("end")
                }
                .frame(maxWidth: Self.width)
                .padding(.horizontal, 24).padding(.top, 12)
                // Like any conversation, it begins at the box and grows upwards.
                .frame(maxWidth: .infinity, minHeight: height, alignment: .bottom)
                .onGeometryChange(for: Place.self) {
                    Place(end: $0.frame(in: .scrollView).maxY, content: $0.size.height, view: $0.bounds(of: .scrollView)?.height ?? 0)
                } action: { now in
                    // Only the user moves it without anything else changing.
                    if now.content == place.content, now.view == place.view { atEnd = now.end <= now.view + 24 }
                    else if atEnd { scroll.scrollTo("end", anchor: .bottom) }
                    place = now
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ids)
            }
            .defaultScrollAnchor(.bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onReceive(HomeDraft.shared.wrote) {
                atEnd = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if home.shows == .all {
            HomeEmpty(reading: feed.reading)
        } else {
            HStack(spacing: 10) {
                Text(home.shows.nothing).font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                Button("Show all") { home.shows = .all }.buttonStyle(PromptButtonStyle(.secondary, .bar))
            }
            .padding(.bottom, 14)
        }
    }

    private func newSince(_ date: Date) -> some View {
        HStack(spacing: 12) {
            WorkspaceStyle.stroke.frame(height: 1)
            Text("New since \(HomeTime.label(date))").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).fixedSize()
            WorkspaceStyle.stroke.frame(height: 1)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// When something happened, in as few words as say it.
enum HomeTime {
    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) || now.timeIntervalSince(date) < 8 * 3600 { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        return days < 7 ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

private struct HomeEmpty: View {
    @EnvironmentObject private var store: Store
    let reading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(reading ? "Looking at your sessions…" : "All quiet.").font(.system(size: 13, weight: .semibold))
            if !reading {
                Text(store.groups.contains { $0.localFolder != nil || $0.isRemote }
                     ? "Write to a project below and an agent starts on it. What your sessions do and ask shows up here."
                     : "Open the folder of a project first. What its sessions do and ask shows up here.")
                    .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                if !store.groups.contains(where: { $0.localFolder != nil || $0.isRemote }) {
                    Button("Open Folder…") { store.openFolderPanel() }.buttonStyle(PromptButtonStyle(.primary, .card))
                }
            }
        }
        .padding(.bottom, 14)
    }
}

/// What an entry says of its session.
struct HomeLine: Equatable {
    enum Tone { case plain, quiet, asks, failed }
    let text: String
    let tone: Tone

    init(_ rt: TabRuntime, glance: SessionGlance?, sent: HomeFeed.Sent?, waits: Bool = false) {
        if rt.needsDecision {
            (text, tone) = (glance?.said ?? "Needs your answer to go on.", .asks)
        } else if waits {
            (text, tone) = ("Gets your message once you’ve answered.", .quiet)
        } else if sent?.failed == true {
            (text, tone) = ("Your message didn’t get there. It waits in this session’s box.", .failed)
        } else if sent?.underway == true, rt.shownState != .working {
            (text, tone) = (rt.agentConnected ? "Sending…" : "Starting…", .quiet)
        } else if rt.shownState == .working {
            // What was said stands for the turn before until this one is known.
            (text, tone) = (glance?.progress ?? rt.shownDetail ?? "Working…", .quiet)
        } else if rt.shownState == .error {
            (text, tone) = (rt.shownDetail ?? "Stopped with an error.", .failed)
        } else if let said = glance?.said {
            (text, tone) = (said, .plain)
        } else if rt.shownState == nil, glance?.doing != nil {
            (text, tone) = ("Stopped while it was at work.", .quiet)
        } else if rt.shownState == .done {
            // What it said last is read a moment later.
            (text, tone) = ("Finished.", .quiet)
        } else {
            (text, tone) = (glance?.asked.map { "Last asked: " + $0 } ?? "Nothing said yet.", .quiet)
        }
    }

    var color: Color {
        switch tone {
        case .plain: WorkspaceStyle.text
        case .quiet: WorkspaceStyle.muted
        case .asks: WorkspaceStyle.amber
        case .failed: WorkspaceStyle.red
        }
    }
}

/// One session: who it is, what it said or does, and what can be done about that.
private struct HomeEntry: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var delivery = PromptDelivery.shared
    let tab: TabItem
    let group: TabGroup
    let glance: SessionGlance?
    let sent: HomeFeed.Sent?
    let at: Date?
    @State private var hovering = false

    /// Longer lines are hard to read, and leave no room beside them.
    private static let measure: CGFloat = 650

    private var provider: SessionProvider { store.transcriptProvider(of: tab) }

    var body: some View { WithRuntime(tab.id) { rt in content(rt) } }

    private func content(_ rt: TabRuntime) -> some View {
        let line = HomeLine(rt, glance: glance, sent: sent, waits: delivery.held[tab.id]?.isEmpty == false)
        return VStack(alignment: .leading, spacing: 12) {
            if let sent { bubble(sent) }
            HStack(alignment: .top, spacing: 14) {
                icon(rt)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        title(rt)
                        // The card says by itself that it wants an answer.
                        if line.tone != .asks || glance?.said != nil || !hasCard(rt) {
                            // What was read before steps back behind what is new.
                            Text(line.text).font(.system(size: 13)).lineSpacing(4)
                                .foregroundStyle(line.tone == .plain && !rt.hasNews ? WorkspaceStyle.muted : line.color)
                                .lineLimit(line.tone == .asks ? 5 : rt.hasNews ? 3 : 2).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: Self.measure, alignment: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(line.tone == .plain ? line.text : "")
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                    if hasCard(rt) {
                        // The card keeps its own distance to the edges of a message box.
                        HomeCard(tab: tab, provider: provider, runtime: rt, store: store).padding(.horizontal, -12).padding(.top, 5)
                    } else if rt.hasNews, provider.isAgent { actions }
                }
            }
        }
        .padding(.vertical, 14)
        .onHover { hovering = $0 }
        .readsAhead(tab.id)
        .contextMenu {
            Button("Open", action: open)
            Button("Reply") { HomeDraft.shared.reply(to: tab.id) }
            if rt.hasNews { Button("Mark as Seen", action: settle) }
            if !rt.needsDecision, rt.shownState != .working {
                Divider()
                Button("Hide Until Something Happens") { store.clearAttention(tab.id); HomeFeed.shared.hide(tab.id) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The project, with what its session is up to at the corner as in the strip.
    private func icon(_ rt: TabRuntime) -> some View {
        WorkspaceProjectIcon(name: group.name, image: ProjectIcons.image(named: group.icon), pinned: group.pinned, size: 32)
            .overlay(alignment: .bottomTrailing) {
                if let color = state(rt).color {
                    StatusDot(color: color, pulsing: rt.shownState == .working, size: 9)
                        .overlay(Circle().stroke(WorkspaceStyle.background, lineWidth: 2)).offset(x: 2, y: 2)
                }
            }
            .help([group.name, state(rt).name].joined(separator: "\n")).onTapGesture(perform: open)
    }

    private func title(_ rt: TabRuntime) -> some View {
        HStack(spacing: 8) {
            Text(tab.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).lineLimit(1).layoutPriority(1)
                .rowName(action: open).accessibilityValue(state(rt).name)
            if group.name.lowercased() != tab.name.lowercased() {
                Text(group.name).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if hovering, provider.isAgent {
                Button { HomeDraft.shared.reply(to: tab.id) } label: { Image(systemName: "arrowshape.turn.up.left") }
                    .buttonStyle(IconButtonStyle(size: 18)).foregroundStyle(WorkspaceStyle.muted)
                    .named("Reply to \(tab.name)")
            }
            if let at {
                Text(HomeTime.label(at)).font(.system(size: 11)).monospacedDigit().foregroundStyle(WorkspaceStyle.muted).fixedSize()
            }
        }
        .frame(height: 18)
    }

    private func state(_ rt: TabRuntime) -> (color: Color?, name: String) {
        if rt.needsDecision { return (Palette.needs, "Needs you") }
        switch rt.shownState {
        case .error: return (Palette.error, "Error")
        case .working: return (Palette.working, "Working")
        default: return rt.hasNews ? (Palette.done, "Done, not seen yet") : (nil, "Seen")
        }
    }

    private func bubble(_ sent: HomeFeed.Sent) -> some View {
        let name = Text(verbatim: "@\(group.name) ").fontWeight(.semibold).foregroundStyle(WorkspaceProjectIcon.tint(of: group.name))
        let files = Text(verbatim: sent.files == 0 ? "" : "  \(sent.files) file\(sent.files == 1 ? "" : "s")").foregroundStyle(WorkspaceStyle.muted)
        return (name + Text(verbatim: sent.text) + files)
            .font(.system(size: 13)).lineSpacing(3).foregroundStyle(WorkspaceStyle.ink).lineLimit(8)
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(WorkspaceStyle.hover, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 5, topTrailingRadius: 14, style: .continuous))
            .frame(maxWidth: HomeStream.width * 0.76, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("You to \(group.name): \(sent.text)")
    }

    private func hasCard(_ rt: TabRuntime) -> Bool {
        guard provider.isAgent, !rt.exited else { return false }
        if rt.needsDecision || rt.awaitsPermission { return true }
        // A first start can ask about the folder, before the agent is there to say so.
        if rt.statusState == nil, sent?.underway == true { return true }
        return provider == .codex && rt.statusState == .done && CodexManager.shared.settings[tab.id]?.plan == true
    }

    private var actions: some View {
        HStack(spacing: 7) {
            if let glance, glance.files > 0 {
                Button("Review +\(glance.added) −\(glance.removed)") { store.review(tab.id) }
                    .help("See what it changed in \(glance.files) file\(glance.files == 1 ? "" : "s")")
            } else {
                Button("Reply") { HomeDraft.shared.reply(to: tab.id) }
            }
            Button("Looks good", action: settle).help("Nothing more to do here")
        }
        .buttonStyle(PromptButtonStyle(.secondary, .bar))
        .padding(.top, 9)
    }

    private func open() { store.selectedTabID = tab.id }

    /// Seen and settled: its task is done too.
    private func settle() {
        store.clearAttention(tab.id)
        HomeTasks.shared.finish(of: tab.id)
    }
}

/// The card of a session that asks something, fed by its conversation.
struct HomeCard: View {
    let provider: SessionProvider
    let runtime: TabRuntime
    @StateObject private var model: SessionTranscript

    init(tab: TabItem, provider: SessionProvider, runtime: TabRuntime, store: Store) {
        self.provider = provider
        self.runtime = runtime
        let id = tab.id
        _model = StateObject(wrappedValue: TranscriptModels.shared.model(
            for: tab, provider: provider, claudeFile: { [weak store] in store?.claudeTranscriptURL(for: id) },
            claudeFolder: { [weak store] in store?.claudeProjectFolderURL(for: id) }, codexThread: { [weak store] in store?.tab(id)?.codexThreadID }))
    }

    var body: some View {
        VStack(spacing: 0) { SessionCards(model: model, provider: provider, runtime: runtime) }
            .environment(\.briefCards, true)
            .onAppear { TranscriptModels.shared.show(model) }
            .onDisappear { TranscriptModels.shared.hide(model) }
    }
}

// MARK: - The box

/// A project or a session a message can go to, as "@" lists it.
struct HomeTarget: Identifiable, Equatable {
    let aim: HomeDraft.Aim
    let name: String
    /// The project of a session; nil for a project itself.
    var project: String?

    var id: UUID {
        switch aim { case .session(let id), .project(let id): id }
    }

    /// The word being written after an "@", at the end of the text.
    static func token(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@"), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
        let word = text[text.index(after: at)...]
        return word.count <= 40 && !word.contains(where: { $0.isWhitespace || $0 == "/" }) ? String(word) : nil
    }

    static func matching(_ word: String, in groups: [TabGroup], sessions: Bool, most: Int = 7) -> [HomeTarget] {
        let word = word.lowercased()
        func fits(_ name: String) -> Bool {
            let name = name.lowercased()
            return name.hasPrefix(word) || name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(word) }
        }
        let projects = groups.filter { fits($0.name) }.map { HomeTarget(aim: .project($0.id), name: $0.name) }
        // Every session under a bare "@" would bury the projects.
        guard sessions, !word.isEmpty else { return Array(projects.prefix(most)) }
        let others = groups.flatMap { group in group.tabs.filter { $0.resolvedProvider(in: group).isAgent && fits($0.name) }
            .map { HomeTarget(aim: .session($0.id), name: $0.name, project: group.name) } }
        return Array((projects + others).prefix(most))
    }

    /// The text without the "@…" at its end.
    static func without(_ word: String, _ text: String) -> String {
        guard text.hasSuffix("@" + word) else { return text }
        return String(text.dropLast(word.count + 1))
    }

    /// A project written out in full, "@shop ", needs no list.
    static func spelled(in text: String, groups: [TabGroup]) -> (target: HomeTarget, rest: String)? {
        guard text.last == " ", let word = token(in: String(text.dropLast())), !word.isEmpty,
              let group = groups.first(where: { $0.name.lowercased() == word.lowercased() }) else { return nil }
        return (HomeTarget(aim: .project(group.id), name: group.name), without(word, String(text.dropLast())))
    }
}

private struct HomeBox: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var draft = HomeDraft.shared
    @State private var text = ComposeDrafts.text[HomeDraft.id] ?? ""
    @State private var files = ComposeDrafts.attachments[HomeDraft.id] ?? []
    @State private var focused = false
    @State private var dropping = false
    @State private var picked = 0
    /// The list under this word was closed.
    @State private var dismissed: String?
    @State private var pasting: Any?
    /// The projects as they stood in the strip when Home came up. What works moves up there; here
    /// it would slide out from under the pointer.
    @State private var order: [UUID] = []
    @State private var saving: DispatchWorkItem?

    private static let types = [UTType.fileURL, .image, .png, .tiff]

    private var projects: [TabGroup] {
        let (busy, idle) = store.stripProjects, all = busy + idle
        return order.compactMap { id in all.first { $0.id == id } } + all.filter { !order.contains($0.id) }
    }
    private var wordless: Bool { text.allSatisfy(\.isWhitespace) }
    private var empty: Bool { wordless && (draft.kind != .message || files.isEmpty) }

    private var choices: [HomeTarget] {
        guard draft.kind != .note, focused, let word = HomeTarget.token(in: text), word != dismissed else { return [] }
        return HomeTarget.matching(word, in: projects, sessions: draft.kind == .message)
    }

    var body: some View {
        let aim = draft.aim(in: store), choices = choices
        VStack(alignment: .leading, spacing: 0) {
            if let notice = draft.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted).lineLimit(2).help(notice)
                    .padding(.horizontal, 14).padding(.top, 9)
            }
            if draft.kind == .message, !files.isEmpty { attached }
            PromptEditor(tabID: HomeDraft.id, text: typed, focused: $focused, placeholder: placeholder(aim), lines: 1...12) { key in
                switch key {
                case .submit, .submitAndAdvance: submit(); return true
                case .up: return move(-1)
                case .down: return move(1)
                case .tab: return accept()
                case .escape: return dismiss()
                }
            }
            .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 9)
            HStack(spacing: 8) {
                kinds
                if draft.kind != .note {
                    WorkspaceStyle.stroke.frame(width: 1, height: 16)
                    ScrollView(.horizontal, showsIndicators: false) { targets(aim) }
                }
                Spacer(minLength: 0)
                Button(action: submit) {
                    Image(systemName: draft.kind == .message ? "arrow.up" : "plus").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(empty ? Color.secondary : WorkspaceStyle.onAccent)
                        .frame(width: 27, height: 27).background(empty ? Color.primary.opacity(0.08) : WorkspaceStyle.accent, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).disabled(empty)
                .named(draft.kind == .message ? "Send (Return)" : draft.kind == .task ? "Add the task (Return)" : "Add the note (Return)")
            }
            .padding(.horizontal, 9).padding(.bottom, 9)
        }
        .background(WorkspaceStyle.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(dropping || focused ? WorkspaceStyle.accent.opacity(dropping ? 1 : 0.56) : WorkspaceStyle.stroke, lineWidth: dropping ? 1.5 : 1))
        .overlay(alignment: .top) { list(choices) }
        .frame(maxWidth: HomeStream.width)
        .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 20)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onPasteCommand(of: Self.types) { ComposeBox.take($0, add: add) }
        .onDrop(of: Self.types, isTargeted: $dropping) { ComposeBox.take($0, add: add); return true }
        .onChange(of: text) { _, now in changed(now) }
        .onChange(of: choices) { picked = 0 }
        .onReceive(draft.focus) { focused = true }
        .onReceive(ComposeDrafts.changed) {
            let words = ComposeDrafts.text[HomeDraft.id] ?? "", kept = ComposeDrafts.attachments[HomeDraft.id] ?? []
            if words != text { text = words }
            if kept != files { files = kept }
        }
        .onAppear {
            order = projects.map(\.id)
            focused = true
            // ⌘V with a picture or files on the clipboard attaches them; text is the field's own.
            pasting = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard HomeDraft.shared.kind == .message, let editor = NSApp.keyWindow?.firstResponder as? PromptTextView,
                      editor.ownerID == HomeDraft.id, !editor.hasMarkedText(),
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
                return ComposeBox.pasteFiles(add) ? nil : event
            }
        }
        .onDisappear {
            if let pasting { NSEvent.removeMonitor(pasting) }
            pasting = nil
            ComposeDrafts.save()
        }
    }

    // MARK: What is written

    private var typed: Binding<String> {
        Binding(get: { text }, set: { text = $0; ComposeDrafts.text[HomeDraft.id] = $0 })
    }

    private func changed(_ now: String) {
        if draft.kind == .message, let (rest, found) = ComposeBox.imagePaths(in: now), !found.isEmpty {
            text = rest
            add(found)
            return
        }
        if draft.kind != .note, let (target, rest) = HomeTarget.spelled(in: now, groups: store.groups) {
            choose(target)
            text = rest
        }
        ComposeDrafts.text[HomeDraft.id] = text
        if draft.notice != nil, !now.isEmpty { draft.notice = nil }
        if let dismissed, HomeTarget.token(in: now) != dismissed { self.dismissed = nil }
        saveSoon()
    }

    private func saveSoon() {
        saving?.cancel()
        let work = DispatchWorkItem { ComposeDrafts.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func add(_ urls: [URL]) {
        PromptEditor.resizing { for url in urls where !files.contains(url) { files.append(url) } }
        ComposeDrafts.attachments[HomeDraft.id] = files
        saveSoon()
        focused = true
    }

    private var attached: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files, id: \.self) { url in
                    AttachmentChip(url: url) {
                        PromptEditor.resizing { files.removeAll { $0 == url } }
                        ComposeDrafts.attachments[HomeDraft.id] = files
                        saveSoon()
                    }
                }
            }
            .padding(.horizontal, 12).padding(.top, 10)
        }
    }

    private func clear() {
        PromptEditor.resizing { text = ""; files = [] }
        ComposeDrafts.text[HomeDraft.id] = nil
        ComposeDrafts.attachments[HomeDraft.id] = nil
        ComposeDrafts.save()
    }

    private func placeholder(_ aim: HomeDraft.Aim?) -> String {
        switch draft.kind {
        case .task: "Add a task"
        case .note: "Add a note"
        case .message:
            switch aim {
            case .session(let id): "Write to \(store.tab(id)?.name ?? "this session")"
            case .project(let id): "Write to @\(store.groups.first { $0.id == id }?.name ?? "project"), in a new session"
            case nil: "Open a project first"
            }
        }
    }

    private func submit() {
        if accept() { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch draft.kind {
        case .message:
            guard !empty, let aim = draft.aim(in: store) else { return }
            if draft.write(words, files: files, to: aim, in: store) { clear() }
        case .task:
            guard HomeTasks.shared.add(words, project: draft.taskProject) != nil else { return }
            clear()
            HomeState.shared.showSide()
        case .note:
            guard !words.isEmpty else { return }
            guard HomeNotes.add(words) else { draft.notice = "The notes can’t be written right now."; return }
            clear()
            HomeState.shared.showSide()
        }
    }

    // MARK: Whom it is for

    private var kinds: some View {
        HStack(spacing: 2) {
            ForEach(HomeDraft.Kind.allCases, id: \.self) { kind in
                let on = draft.kind == kind
                Button(kind.rawValue.capitalized) { draft.write(kind) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(on ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                    .padding(.horizontal, 9).frame(height: 25)
                    .background(on ? WorkspaceStyle.stroke : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }.fixedSize()
    }

    @ViewBuilder private func targets(_ aim: HomeDraft.Aim?) -> some View {
        let all = projects, message = draft.kind == .message
        let chosen: UUID? = if message { if case .project(let id) = aim { id } else { nil } } else { draft.taskProject }
        // The four next to the house, and the chosen one wherever it stands.
        let first = Array(all.prefix(4)), shown = first + all.dropFirst(4).filter { $0.id == chosen }
        HStack(spacing: 5) {
            if message, case .session(let id) = aim, let tab = store.tab(id) {
                let tint = store.group(containing: id).map { WorkspaceProjectIcon.tint(of: $0.name) } ?? WorkspaceStyle.accent
                HStack(spacing: 5) {
                    Text(tab.name).lineLimit(1).frame(maxWidth: 190).fixedSize()
                    Button { draft.aim = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).named("Write to a project instead")
                }
                .modifier(HomeChip(tint: tint, chosen: true))
            }
            ForEach(shown) { group in
                Button {
                    if message { draft.aim = .project(group.id) } else { draft.taskProject = chosen == group.id ? nil : group.id }
                    draft.notice = nil
                    focused = true
                } label: {
                    Text("@" + group.name).lineLimit(1).fixedSize()
                        .modifier(HomeChip(tint: WorkspaceProjectIcon.tint(of: group.name), chosen: chosen == group.id))
                }
                .buttonStyle(.plain)
                .help(message ? "A new session in \(group.name)" : "The task is for \(group.name)")
                .accessibilityAddTraits(chosen == group.id ? .isSelected : [])
            }
            if message || all.count > 4 { more(all, message: message) }
        }
        .padding(.horizontal, 1)
    }

    private func more(_ all: [TabGroup], message: Bool) -> some View {
        Menu {
            Section(message ? "New session in" : "For") {
                ForEach(all) { group in
                    Button(group.name) { if message { draft.aim = .project(group.id) } else { draft.taskProject = group.id }; focused = true }
                }
            }
            if message {
                Section("Go on in") {
                    ForEach(all) { group in
                        let sessions = group.tabs.filter { $0.resolvedProvider(in: group).isAgent }
                        if !sessions.isEmpty {
                            Menu(group.name) { ForEach(sessions) { tab in Button(tab.name) { draft.reply(to: tab.id) } } }
                        }
                    }
                }
            }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(IconButtonStyle(size: 24)).foregroundStyle(WorkspaceStyle.muted)
            .fixedSize().named(message ? "Other projects and sessions" : "Other projects")
    }

    // MARK: The list under "@"

    @ViewBuilder private func list(_ choices: [HomeTarget]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            if !choices.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(choices.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 8) {
                            Text("@" + (item.project ?? item.name)).foregroundStyle(WorkspaceProjectIcon.tint(of: item.project ?? item.name)).fontWeight(.semibold)
                            Text(item.project == nil ? "New session" : item.name).foregroundStyle(item.project == nil ? WorkspaceStyle.muted : WorkspaceStyle.ink)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 12)).lineLimit(1)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(index == picked ? Color.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { picked = index; _ = accept() }
                    }
                }
                .padding(4)
                .background(WorkspaceStyle.raised, in: shape).clipShape(shape)
                .overlay(shape.strokeBorder(WorkspaceStyle.stroke).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 3)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: choices.isEmpty)
        .alignmentGuide(.top) { $0[.bottom] + 6 }
    }

    private func move(_ step: Int) -> Bool {
        let count = choices.count
        guard count > 0 else { return false }
        picked = (picked + step + count) % count
        return true
    }

    private func accept() -> Bool {
        let choices = choices
        guard choices.indices.contains(picked), let word = HomeTarget.token(in: text) else { return false }
        choose(choices[picked])
        text = HomeTarget.without(word, text)
        ComposeDrafts.text[HomeDraft.id] = text
        return true
    }

    private func choose(_ target: HomeTarget) {
        draft.notice = nil
        if draft.kind == .message { draft.aim = target.aim } else { draft.taskProject = target.id }
    }

    private func dismiss() -> Bool {
        if !choices.isEmpty { dismissed = HomeTarget.token(in: text); return true }
        if case .session = draft.aim { draft.aim = nil; return true }
        return false
    }
}

private struct HomeChip: ViewModifier {
    let tint: Color
    let chosen: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content.font(.system(size: 12, weight: chosen ? .semibold : .medium)).foregroundStyle(chosen ? tint : WorkspaceStyle.faint)
            .padding(.horizontal, 8).frame(height: 25)
            .background(hovering && !chosen ? WorkspaceStyle.hover : .clear, in: shape)
            .overlay(shape.strokeBorder(chosen ? tint : .clear))
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

// MARK: - Tasks and notes

private struct HomeSide: View {
    @ObservedObject private var home = HomeState.shared
    @State private var height: CGFloat = 700
    let theme: Theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text("Tasks").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { HomeDraft.shared.write(.task) } label: { Image(systemName: "plus") }
                    .buttonStyle(IconButtonStyle(size: 28)).named("Add a task")
                Button { home.toggleSide() } label: { Image(systemName: "sidebar.trailing") }
                    .buttonStyle(IconButtonStyle(size: 28)).named("Hide tasks and notes (⌥⌘F)")
            }
            .foregroundStyle(WorkspaceStyle.muted)
            .padding(.leading, 20).padding(.trailing, 16)
            .workspaceHeader()
            VStack(alignment: .leading, spacing: 0) {
                HomeTaskList(limit: max(120, height * 0.5))
                HomeNotes(theme: theme).padding(.top, 24)
            }
            .padding(.leading, 20).padding(.trailing, 16).padding(.vertical, 12)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

private struct HomeTaskList: View {
    @ObservedObject private var tasks = HomeTasks.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let limit: CGFloat

    var body: some View {
        let shown = tasks.shown
        VStack(alignment: .leading, spacing: 0) {
            if shown.isEmpty {
                Text("What’s to be done, by you or by an agent.").font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            } else {
                PermissionSection(limit: limit) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { HomeTaskRow(task: $0) }
                        if shown.contains(where: \.done) {
                            Button("Clear done") { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { tasks.clearDone() } }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted)
                                .padding(.leading, 25).padding(.vertical, 5)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: shown.map(\.id))
                }
            }
        }
        .foregroundStyle(WorkspaceStyle.ink)
    }
}

private struct HomeTaskRow: View {
    @EnvironmentObject private var store: Store
    let task: HomeTask
    @State private var hovering = false
    @State private var editing: String?
    @FocusState private var field: Bool

    private var tasks: HomeTasks { .shared }
    private var project: TabGroup? { task.project.flatMap { id in store.groups.first { $0.id == id } } }
    /// The session that has it, while it is there.
    private var session: TabItem? { task.sentTo.flatMap(store.tab) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button { tasks.toggle(task.id) } label: { tick }
                .buttonStyle(.plain).accessibilityLabel(task.text).accessibilityValue(task.done ? "Done" : "Open")
            if editing != nil {
                TextField("Task", text: Binding(get: { editing ?? "" }, set: { editing = $0 }), axis: .vertical)
                    .textFieldStyle(.plain).focused($field).takesKeyboard($field)
                    .onSubmit(keep).onExitCommand { editing = nil }
                    .onChange(of: field) { _, now in if !now { keep() } }
            } else {
                Text(task.text).strikethrough(task.done).foregroundStyle(task.done ? WorkspaceStyle.muted : WorkspaceStyle.ink)
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle()).onTapGesture { editing = task.text }
                    .help("Click to edit")
                trailing
            }
        }
        .font(.system(size: 13)).padding(.vertical, 4)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit") { editing = task.text }
            if let session { Button("Open “\(session.name)”") { store.selectedTabID = session.id } }
            if !task.done {
                Menu("Start in") { ForEach(store.groups) { group in Button(group.name) { start(in: group.id) } } }
            }
            Divider()
            Button("Delete", role: .destructive) { tasks.remove(task.id) }
        }
    }

    private var tick: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape.fill(task.done ? WorkspaceStyle.muted : .clear)
            .overlay(shape.strokeBorder(task.done ? .clear : hovering ? WorkspaceStyle.ink : WorkspaceStyle.muted, lineWidth: 1.5))
            .overlay { if task.done { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(WorkspaceStyle.background) } }
            .frame(width: 16, height: 16)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            .contentShape(Rectangle().inset(by: -4))
    }

    @ViewBuilder private var trailing: some View {
        if let session, let group = store.group(containing: session.id) {
            WithRuntime(session.id) { rt in
                let marked = !task.done && (rt.needsDecision || rt.shownState == .working || rt.hasNews)
                Button { store.selectedTabID = session.id } label: {
                    name(group).padding(.leading, marked ? 11 : 0).overlay(alignment: .leading) {
                        if marked {
                            Circle().fill(rt.needsDecision ? Palette.needs : rt.shownState == .working ? Palette.working : Palette.done).frame(width: 6, height: 6)
                        }
                    }
                }.buttonStyle(.plain).help("Open “\(session.name)”")
            }
        } else if task.done { if let project { name(project) } } else if let project {
            HStack(spacing: 6) {
                if !hovering { name(project) }
                Button("Start") { start(in: project.id) }.modifier(HomeStart()).help("Give it to an agent in \(project.name)")
            }
        } else {
            Menu("Start") { ForEach(store.groups) { group in Button("In \(group.name)") { start(in: group.id) } } }
                .menuStyle(.button).menuIndicator(.hidden).modifier(HomeStart()).help("Give it to an agent")
        }
    }

    private func name(_ group: TabGroup) -> some View {
        Text(group.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceProjectIcon.tint(of: group.name))
            .lineLimit(1).frame(maxWidth: 90, alignment: .trailing).fixedSize()
    }

    private func start(in project: UUID) { tasks.start(task.id, in: project, store: store) }

    private func keep() {
        guard let words = editing else { return }
        editing = nil
        if words != task.text { tasks.rewrite(task.id, words) }
    }
}

private struct HomeStart: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content.buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceStyle.mint)
            .padding(.horizontal, 7).frame(height: 21)
            .background(hovering ? WorkspaceStyle.hover : WorkspaceStyle.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize().onHover { hovering = $0 }
    }
}

/// One page of notes for everything, beside the pages of the projects. A file in omux's own folder.
struct HomeNotes: View {
    /// Kept open, so that a note can be added at once.
    @MainActor static let page = NotesDocument.page(NotesPlace(
        url: Persistence.directory.appendingPathComponent("Notes", isDirectory: true).appendingPathComponent("home.md"), inProject: false))

    /// Puts a note under the ones that are there.
    @MainActor static func add(_ words: String) -> Bool {
        guard page.state == .ready else { return false }
        page.appendReply(words)
        return true
    }

    @ObservedObject private var document = HomeNotes.page
    @State private var selection = ""
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Notes").font(.system(size: 13, weight: .semibold)).foregroundStyle(WorkspaceStyle.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let problem = document.problem {
                    Text("Not saved").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.error)
                        .help("These notes couldn't be saved: \(problem) They are tried again as you type.")
                }
            }.frame(height: 24)
            if document.changedOnDisk {
                HStack(spacing: 6) {
                    Text("Changed elsewhere.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.amber)
                    Spacer(minLength: 0)
                    Button("Reload") { document.reload() }.help("Take the file as it is now, and drop what you typed since")
                    Button("Keep mine") { document.keepMine() }.help("Write what you typed over the change")
                }.buttonStyle(PromptButtonStyle(.secondary, .row)).padding(.vertical, 4)
            }
            switch document.state {
            case .reading: Color.clear
            case .unreadable(let why): Text(why).font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
            case .ready:
                NotesEditor(text: Binding(get: { document.text }, set: { document.edit($0) }), theme: theme, selection: $selection)
                    .overlay(alignment: .topLeading) {
                        if document.text.isEmpty {
                            Text("Anything worth keeping. Saved as you type.")
                                .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                                .padding(.leading, 14).padding(.top, 10).allowsHitTesting(false)
                        }
                    }
                    // The text stands under its heading, not a text view's margin further in.
                    .padding(.leading, -14).padding(.top, -4)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onDisappear { document.save() }
    }
}
