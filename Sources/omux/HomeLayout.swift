import SwiftUI

enum HomeWidget: String, CaseIterable, Codable, Identifiable {
    case waiting, working, todos, workflows, pulls, projects, today, week, limits, models, tools
    var id: Self { self }
    var title: String {
        switch self {
        case .waiting: "Needs you"
        case .working: "Agent activity"
        case .todos: "To do"
        case .workflows: "Workflows"
        case .pulls: "Pull requests"
        case .projects: "Projects"
        case .today: "Activity today"
        case .week: "Tokens written · Last 7 days"
        case .limits: "Limits"
        case .models: "Models"
        case .tools: "Tools"
        }
    }
    var icon: String {
        switch self {
        case .waiting: "bell"
        case .working: "bolt"
        case .todos: "checklist"
        case .workflows: "point.3.connected.trianglepath.dotted"
        case .pulls: "arrow.triangle.pull"
        case .projects: "folder"
        case .today: "waveform.path.ecg"
        case .week: "chart.bar"
        case .limits: "gauge.with.dots.needle.33percent"
        case .models: "cpu"
        case .tools: "wrench.and.screwdriver"
        }
    }
}

enum HomeZone: String, CaseIterable, Codable {
    case top = "Full width above", left = "Left", right = "Right", bottom = "Full width below"
}

struct HomeLayout: Codable, Equatable {
    // Preserve saved layouts while giving new workspaces a calmer starting point.
    static let workspace = HomeLayout(zones: [.top: [.waiting, .working], .left: [.todos], .right: [.workflows]])
    var zones: [HomeZone: [HomeWidget]] = [
        .left: [.waiting, .working, .todos, .workflows, .pulls, .projects],
        .right: [.today, .week, .limits, .models], .bottom: [.tools]
    ]
    var split = 0.55
    var hidden: [HomeWidget] { HomeWidget.allCases.filter { zone(of: $0) == nil } }
    func zone(of card: HomeWidget) -> HomeZone? { HomeZone.allCases.first { zones[$0]?.contains(card) == true } }
    mutating func place(_ card: HomeWidget, in zone: HomeZone?, before target: HomeWidget? = nil) {
        guard target != card else { return }
        for key in HomeZone.allCases where zones[key]?.contains(card) == true {
            zones[key]?.removeAll { $0 == card }
        }
        guard let zone else { return }
        var list = zones[zone] ?? []
        let index = target.flatMap { list.firstIndex(of: $0) } ?? list.count
        list.insert(card, at: index)
        zones[zone] = list
    }
    static func load(_ data: Data) -> Self {
        guard let saved = try? JSONDecoder().decode(Self.self, from: data),
              (0.35...0.65).contains(saved.split) else { return Self() }
        let cards = saved.zones.values.flatMap { $0 }
        return cards.count == Set(cards).count ? saved : Self()
    }
    func destination(_ point: CGPoint, zones frames: [HomeZone: CGRect], cards: [HomeWidget: CGRect]) -> (HomeZone, HomeWidget?)? {
        guard let zone = HomeZone.allCases.first(where: { frames[$0]?.insetBy(dx: -8, dy: -6).contains(point) == true }) else { return nil }
        let before = zones[zone]?.first { card in
            guard let rect = cards[card] else { return false }
            return point.y < rect.midY
        }
        return (zone, before)
    }
}

struct HomeBoard<Content: View>: View {
    let width: CGFloat
    @Binding var editing: Bool
    @Binding var layout: HomeLayout
    @ViewBuilder var content: (HomeWidget) -> Content
    @State private var previous = [HomeLayout]()
    @State private var future = [HomeLayout]()
    @State private var frames = [HomeZone: CGRect]()
    @State private var cards = [HomeWidget: CGRect]()
    @GestureState private var drag: Drag?
    @GestureState private var divider: CGFloat = 0
    @State private var reset = false
    private struct Drag {
        let card: HomeWidget
        let point: CGPoint
    }
    private var drop: (HomeZone, HomeWidget?)? {
        guard let drag else { return nil }
        return layout.destination(drag.point, zones: frames, cards: cards)
    }
    private func save(_ next: HomeLayout, record: Bool = true) {
        guard next != layout else { return }
        if record {
            previous = Array((previous + [layout]).suffix(30))
            future.removeAll()
        }
        layout = next
    }
    private func move(_ card: HomeWidget, to zone: HomeZone?, before other: HomeWidget? = nil) {
        var next = layout
        next.place(card, in: zone, before: other)
        save(next)
    }
    private func leftWidth(_ offset: CGFloat) -> CGFloat {
        let available = width - 16
        let minimum = max(310, available * 0.35)
        return min(available - minimum, max(minimum, available * layout.split + offset))
    }
    var body: some View {
        VStack(spacing: editing ? 12 : 26) {
            if editing { controls }
            zone(.top)
            if width >= 730 && (editing || (occupied(.left) && occupied(.right))) {
                HStack(alignment: .top, spacing: 16) {
                    zone(.left).frame(width: leftWidth(divider))
                    zone(.right).frame(width: width - 16 - leftWidth(divider))
                }.overlay(alignment: .topLeading) {
                    if editing { resizeHandle.offset(x: leftWidth(divider)) }
                }
            } else {
                zone(.left)
                zone(.right)
            }
            zone(.bottom)
            if !editing && layout.hidden.count == HomeWidget.allCases.count {
                Button("Choose cards for Home") { editing = true }.buttonStyle(PromptButtonStyle())
            }
            if editing && !layout.hidden.isEmpty { hiddenCards }
        }
        .frame(width: width, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if let drag {
                Label(drag.card.title, systemImage: drag.card.icon)
                    .font(.system(size: 12, weight: .medium)).padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                    .fixedSize().position(drag.point).allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "home-board")
        .alert("Restore the default Home layout?", isPresented: $reset) {
            Button("Restore") { save(.workspace) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This restores the default cards and sizes. Your sessions and to-dos stay unchanged.") }
    }
    private func occupied(_ zone: HomeZone) -> Bool { !(layout.zones[zone] ?? []).isEmpty }
    @ViewBuilder private func zone(_ zone: HomeZone) -> some View {
        if editing || occupied(zone) {
            let list = layout.zones[zone] ?? []
            VStack(spacing: editing ? 7 : 27) {
                if editing {
                    HStack {
                        Text(zone.rawValue).font(.system(size: 11, weight: .medium))
                        CountBadge(count: list.count)
                        Spacer()
                        if list.isEmpty { Text("Drop here").font(.caption) }
                    }.foregroundStyle(.secondary).padding(.horizontal, 4).frame(height: 22)
                }
                ForEach(list) { card in
                    tile(card, zone)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home-board")) } action: { cards[card] = $0 }
                        .overlay(alignment: .top) {
                            if drop?.0 == zone && drop?.1 == card { insertion.offset(y: -5) }
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(editing ? 8 : 0)
            .background(.primary.opacity(editing ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottom) {
                if drop?.0 == zone && drop?.1 == nil { insertion.offset(y: 3) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home-board")) } action: { frames[zone] = $0 }
            .onDisappear { frames[zone] = nil }
        }
    }
    private var insertion: some View {
        Capsule().fill(Palette.working).frame(height: 2).allowsHitTesting(false)
    }
    private func tile(_ card: HomeWidget, _ zone: HomeZone) -> some View {
        ZStack(alignment: .topTrailing) {
            if editing {
                HStack(spacing: 9) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    Image(systemName: card.icon).frame(width: 16).foregroundStyle(.secondary)
                    Text(card.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Button { move(card, to: nil) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(IconButtonStyle()).help("Hide card")
                }.padding(.horizontal, 10).frame(height: 38).bentoTile()
                    .contentShape(Rectangle()).gesture(dragCard(card))
                    .contextMenu { menu(card, zone) }
            } else {
                content(card)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                            .gesture(dragCard(card)).contextMenu { menu(card, zone) }
                            .help("Drag to move · Right-click for layout options")
                            .padding(.top, card == .working || card == .waiting ? 0 : 6).padding(.trailing, card == .week ? 34 : 6)
                    }
            }
        }.opacity(drag?.card == card ? 0.32 : 1)
    }
    private func dragCard(_ card: HomeWidget) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("home-board"))
            .updating($drag) { value, state, _ in state = Drag(card: card, point: value.location) }
            .onEnded { value in
                if let (zone, next) = layout.destination(value.location, zones: frames, cards: cards) {
                    move(card, to: zone, before: next)
                }
            }
    }
    @ViewBuilder private func menu(_ card: HomeWidget, _ zone: HomeZone) -> some View {
        ForEach(HomeZone.allCases.filter { $0 != zone }, id: \.self) { target in
            Button("Move to " + target.rawValue) { move(card, to: target) }
        }
        Divider()
        Button("Hide " + card.title) { move(card, to: nil) }
        Button("Customize Home…") { editing = true }
    }
    private var resizeHandle: some View {
        Capsule().fill(.secondary.opacity(0.55)).frame(width: 4, height: 46)
            .frame(width: 16, height: 82).contentShape(Rectangle())
            .help("Drag to resize columns")
            .gesture(DragGesture(coordinateSpace: .named("home-board"))
                .updating($divider) { value, state, _ in state = value.translation.width }
                .onEnded { value in
                    var next = layout
                    next.split = min(0.65, max(0.35, leftWidth(value.translation.width) / (width - 16)))
                    save(next)
                })
    }
    private var controls: some View {
        HStack {
            Text(width >= 730 ? "Drag cards to arrange them or drag the divider to resize." : "Drag cards to arrange them.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer()
            Button {
                if let last = previous.popLast() { future.append(layout); save(last, record: false) }
            } label: { Image(systemName: "arrow.uturn.backward") }.disabled(previous.isEmpty).help("Undo layout change")
            Button {
                if let next = future.popLast() { previous.append(layout); save(next, record: false) }
            } label: { Image(systemName: "arrow.uturn.forward") }.disabled(future.isEmpty).help("Redo layout change")
            Button("Reset…") { reset = true }.buttonStyle(PromptButtonStyle(.ghost))
        }.buttonStyle(IconButtonStyle())
    }
    private var hiddenCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hidden cards").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading) {
                ForEach(layout.hidden) { card in
                    Button(card.title, systemImage: "plus") {
                        move(card, to: HomeLayout().zone(of: card))
                    }.buttonStyle(PromptButtonStyle())
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).bentoTile()
    }
}
