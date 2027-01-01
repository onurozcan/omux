import OmuxRemote
import SwiftUI

/// The two lists, and the way to start something from either.
struct Lists: View {
    @Environment(Remote.self) private var remote
    @State private var tab = "home"
    @State private var starting: Start?
    @State private var settings = false

    /// A new session, for this project to begin with.
    struct Start: Identifiable { let project: UUID?; var id: String { project?.uuidString ?? "" } }

    var body: some View {
        @Bindable var remote = remote
        NavigationStack(path: $remote.path) {
            TabView(selection: $tab) {
                Tab("Home", systemImage: "house", value: "home") { HomeList(settings: $settings).fadesAtTheBottom() }.badge(remote.home?.needs.count ?? 0)
                Tab("Projects", systemImage: "square.stack.3d.up", value: "projects") { ProjectList(settings: $settings) { starting = .init(project: $0) }.fadesAtTheBottom() }
            }
            .tabViewBottomAccessory { StartBar { starting = .init(project: nil) } }
            .navigationDestination(for: UUID.self) { SessionScreen(id: $0) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Look.accent)
        .sheet(item: $starting) { NewSession(first: $0.project).presentationDetents([.height(400), .large]).presentationBackground(Look.paper) }
        .sheet(isPresented: $settings) { SettingsScreen() }
    }
}

/// Over the tabs: what comes to mind goes to an agent from anywhere.
private struct StartBar: View {
    let start: () -> Void
    @Environment(Remote.self) private var remote
    @AppStorage("project") private var last = ""

    var body: some View {
        let project = remote.home.flatMap { NewSession.first(in: $0, last: last) }
        Button(action: start) {
            HStack(spacing: 10) {
                if let project { Tile(project, size: 24) } else { Image(systemName: "plus").foregroundStyle(Look.muted) }
                Text(project.map { "Start something in \($0.name)" } ?? "Start something").font(.subheadline).foregroundStyle(Look.muted).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14).frame(maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(remote.home?.projects.isEmpty ?? true)
        // The bar it is in has one height.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

private struct ListTop: View {
    let title: String
    @Binding var settings: Bool
    @Environment(Remote.self) private var remote

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title.weight(.bold)).tracking(-0.5).foregroundStyle(Look.ink).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        switch remote.line {
                        case .here: dot(Look.done); Text(remote.mac)
                        case .looking: ProgressView().controlSize(.mini); Text("Looking for \(remote.mac)…")
                        case .away: dot(Look.needs); Text("Not connected")
                        }
                    }.font(.footnote).foregroundStyle(Look.muted).lineLimit(1)
                }
                Spacer()
                Button { settings = true } label: { Image(systemName: "gearshape").font(.body).foregroundStyle(Look.ink).frame(width: 42, height: 42).glassEffect(.regular.interactive(), in: .circle) }
                    .accessibilityLabel("Settings")
            }
            if case .away(let why) = remote.line {
                Text(why).font(.footnote).foregroundStyle(Look.text).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).card(12)
            }
        }
    }

    private func dot(_ colour: Color) -> some View { Circle().fill(colour).frame(width: 7, height: 7) }
}

/// What the sessions of a group have in common, and how many there are.
private struct GroupName: View {
    let text: String
    var colour = Look.muted
    let count: Int
    var body: some View {
        HStack(spacing: 6) {
            Text(text).foregroundStyle(Look.ink)
            Text("\(count)").foregroundStyle(colour).monospacedDigit()
        }.font(.subheadline.weight(.semibold)).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// A session in a line or two: what it does, or what it said last.
struct SessionWords: View {
    let session: RemoteSession
    var lines = 2
    var body: some View {
        text.lineLimit(lines).multilineTextAlignment(.leading)
    }

    private var text: Text {
        let line = session.line ?? session.said ?? (session.state == .idle ? "Nothing said yet" : session.state.spoken)
        guard let code = session.code, !code.isEmpty else { return Text(line) }
        return Text("\(line) \(Text(code).font(.system(.footnote, design: .monospaced)))")
    }
}

private struct SessionRow: View {
    let session: RemoteSession
    @Environment(Remote.self) private var remote

    var body: some View {
        let project = remote.project(session.project)
        NavigationLink(value: session.id) {
            HStack(alignment: .top, spacing: 12) {
                Tile(project, state: session.state)
                VStack(alignment: .leading, spacing: 3) {
                    SessionTitle(name: session.name, project: project?.name, at: session.at)
                    SessionWords(session: session).font(.subheadline).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                    if session.added + session.removed > 0 {
                        Text("\(Text("+\(session.added)").foregroundStyle(Look.done)) \(Text("−\(session.removed)").foregroundStyle(Look.red))").font(.footnote.weight(.medium)).monospacedDigit().padding(.top, 1)
                    }
                }
            }
            .padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityValue(session.state.spoken)
    }
}

/// By what it needs from you: what waits for an answer, what is at work, what is done.
private struct HomeList: View {
    @Binding var settings: Bool
    @Environment(Remote.self) private var remote
    @State private var all = false

    var body: some View {
        ScrollViewReader { scroll in list.environment(\.showWhole, .init(list: scroll)) }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ListTop(title: "Home", settings: $settings).padding(.bottom, 14)
                if let home = remote.home {
                    let needs = home.needs.compactMap(remote.session), working = home.working.compactMap(remote.session), recent = home.recent.compactMap(remote.session)
                    let done = recent.filter { [.fresh, .failed].contains($0.state) }, earlier = recent.filter { ![.fresh, .failed].contains($0.state) }
                    VStack(spacing: 10) { ForEach(needs) { asking($0).id($0.id) } }
                    if !working.isEmpty { group("Working", Look.ice, working).padding(.top, needs.isEmpty ? 0 : 20) }
                    if !done.isEmpty { group("Done", Look.done, done).padding(.top, working.isEmpty ? needs.isEmpty ? 0 : 20 : 12) }
                    if !earlier.isEmpty {
                        group("Earlier", Look.muted, all ? earlier : Array(earlier.prefix(6)), of: earlier.count).padding(.top, needs.isEmpty && working.isEmpty && done.isEmpty ? 0 : 12)
                        if earlier.count > 6, !all {
                            Button("Show all") { withAnimation { all = true } }.font(.footnote.weight(.medium)).foregroundStyle(Look.muted).frame(maxWidth: .infinity, minHeight: 40)
                        }
                    }
                    if home.sessions.isEmpty { empty }
                } else if remote.line == .looking { ProgressView().frame(maxWidth: .infinity).padding(.top, 120) }
            }
            .padding(.horizontal, 16).padding(.bottom, 12).movesWith(remote)
        }
        .background(Look.background)
    }

    /// What it asks can be answered right here, and read up on in its chat.
    @ViewBuilder private func asking(_ session: RemoteSession) -> some View {
        if let card = session.card { CardView(session: session, card: card, head: true) } else { SessionRow(session: session).padding(.horizontal, 13).card() }
    }

    private func group(_ name: String, _ colour: Color, _ sessions: [RemoteSession], of count: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupName(text: name, colour: colour, count: count ?? sessions.count)
            ForEach(sessions) { SessionRow(session: $0) }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text("No sessions yet").font(.headline).foregroundStyle(Look.ink)
            Text("Write down here what an agent should do. It starts on \(remote.mac).").font(.subheadline).foregroundStyle(Look.muted).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.top, 90).padding(.horizontal, 24)
    }
}

/// By project, as in the Mac's side bar.
private struct ProjectList: View {
    @Binding var settings: Bool
    let start: (UUID) -> Void
    @Environment(Remote.self) private var remote

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ListTop(title: "Projects", settings: $settings)
                ForEach(remote.home?.projects ?? []) { project($0) }
                if remote.home?.projects.isEmpty == true {
                    Text("There are no projects on \(remote.mac) yet.").font(.subheadline).foregroundStyle(Look.muted).frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12).movesWith(remote)
        }
        .background(Look.background)
    }

    private func project(_ project: RemoteProject) -> some View {
        let sessions = project.sessions.compactMap(remote.session)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Tile(project, size: 28)
                Text(project.name).font(.headline).foregroundStyle(Look.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
                if let host = project.host { Text(host).font(.footnote).foregroundStyle(Look.muted).lineLimit(1) }
                Spacer()
                Button { start(project.id) } label: { Image(systemName: "plus").font(.callout.weight(.medium)).foregroundStyle(Look.muted).frame(width: 44, height: 34).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Start a session in \(project.name)")
            }
            if !sessions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(sessions) { session in
                        if session.id != sessions.first?.id { Hairline(inset: 34) }
                        if session.talks { NavigationLink(value: session.id) { line(session) }.buttonStyle(.plain) } else { line(session) }
                    }
                }.card()
            }
        }
    }

    private func line(_ session: RemoteSession) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Circle().fill(session.state.colour ?? .clear).overlay(Circle().strokeBorder(session.state.colour == nil ? Look.muted.opacity(0.6) : .clear, lineWidth: 1.5))
                .frame(width: 10, height: 10).padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                SessionTitle(name: session.name, project: nil, at: session.at)
                SessionWords(session: session, lines: 1).font(.footnote).foregroundStyle(session.state == .needs ? Look.amber : Look.muted)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10).contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityValue(session.state.spoken)
    }
}
