import SwiftUI

struct ProjectActivityPanel: View {
    let folder: String
    let detail: Bool
    let width: CGFloat
    @State private var period = ProjectPeriod.recent
    @State private var snapshot: ProjectMetrics?
    @State private var reload = 0
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("Project activity").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Picker("Period", selection: $period) {
                        ForEach(ProjectPeriod.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                    .accessibilityLabel("Activity period")
                    Button { reload += 1 } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12))
                    }
                    .buttonStyle(IconButtonStyle(size: 24)).disabled(loading)
                    .help("Refresh project activity").accessibilityLabel("Refresh project activity")
                }
                if let snapshot, let totals = snapshot.periods[period] {
                    metrics(totals, snapshot: snapshot)
                    if snapshot.hasHistory {
                        ActivityChart(days: snapshot.calendarDays, heatmap: detail)
                    }
                } else {
                    HStack {
                        if loading { ProgressView().controlSize(.small) }
                        Text(loading ? "Reading local activity…" : "Activity unavailable")
                            .font(.callout).foregroundStyle(WorkspaceStyle.muted)
                    }.frame(minHeight: 100)
                }
            }
            .padding(width < 450 ? 12 : 18)
            .workspacePanel()
            if detail, let snapshot, let totals = snapshot.periods[period] {
                agentBreakdown(totals)
                Text("Active time estimates local agent activity in this folder. Overlapping sessions count once. Gaps over 10 minutes are excluded. Token totals use reported usage. Missing, oversized or unmatched histories can make totals incomplete.")
                    .font(.caption).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                if snapshot.hasGit {
                    Text("Git counts commits on local branches and HEAD. Line totals exclude merge diffs and uncommitted edits.")
                        .font(.caption).foregroundStyle(WorkspaceStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .foregroundStyle(WorkspaceStyle.ink)
        .task(id: reload, priority: .utility) {
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            let result = try? await ProjectMetricsCache.shared.snapshot(in: folder, refresh: reload > 0)
            guard !Task.isCancelled else { return }
            if let result { snapshot = result }
        }
    }

    private func metrics(_ totals: ProjectMetrics.Totals, snapshot: ProjectMetrics) -> some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: width < 535 ? 2 : 4)
        return VStack(spacing: 8) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                metric("Active time", snapshot.hasHistory ? StatsStyle.duration(totals.usage.seconds) : "—",
                       "Estimated from local agent sessions. Parallel time counts once.")
                metric("Sessions", snapshot.hasHistory ? totals.usage.sessions.formatted() : "—",
                       "Recorded agent conversations active during this period")
                metric("Commits", snapshot.hasGit ? totals.commits.formatted() : "—",
                       snapshot.hasGit ? "Local Git history" : "Git history unavailable")
                metric("Tokens", totals.usage.tokens.map(StatsStyle.tokens) ?? "—", "Reported agent usage, including cache tokens")
            }
            HStack(spacing: 6) {
                if snapshot.hasHistory {
                    Text("\(totals.days) active " + (totals.days == 1 ? "day" : "days"))
                } else {
                    Text("Agent history unavailable")
                }
                Spacer(minLength: 0)
                if snapshot.hasGit {
                    Text("+\(StatsStyle.tokens(totals.added))").foregroundStyle(WorkspaceStyle.mint)
                    Text("−\(StatsStyle.tokens(totals.deleted))").foregroundStyle(WorkspaceStyle.red)
                    Text("lines")
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(WorkspaceStyle.muted)
        }
    }

    private func metric(_ title: String, _ value: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 23, weight: .semibold)).monospacedDigit().minimumScaleFactor(0.65)
            Text(title).font(.system(size: 12)).foregroundStyle(WorkspaceStyle.muted)
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(value).help(hint)
    }

    private func agentBreakdown(_ totals: ProjectMetrics.Totals) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("By agent").font(.system(size: 16, weight: .semibold))
            if totals.providers.isEmpty {
                Text("No recorded sessions in this period.").font(.callout).foregroundStyle(WorkspaceStyle.muted)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        Text("Agent").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Time").gridColumnAlignment(.trailing)
                        Text("Sessions").gridColumnAlignment(.trailing)
                        Text("Tokens").gridColumnAlignment(.trailing)
                    }.font(.caption).foregroundStyle(WorkspaceStyle.muted)
                    ForEach(totals.providers.keys.sorted(), id: \.self) { key in
                        if let value = totals.providers[key] {
                            GridRow {
                                HStack(spacing: 7) {
                                    if width >= 410 {
                                        WorkspaceEmblem(agent: key == "claude" ? .claude : key == "codex" ? .codex : .gemini, size: 23)
                                    }
                                    Text(key.capitalized)
                                }
                                Text(StatsStyle.duration(value.seconds))
                                Text(value.sessions.formatted())
                                Text(value.tokens.map(StatsStyle.tokens) ?? "—")
                            }
                        }
                    }
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).workspacePanel()
    }
}

/// One drawing surface and a single hover target for the entire chart.
private struct ActivityChart: View {
    let days: [ProjectMetrics.Day]
    let heatmap: Bool
    @State private var hovered: Int?

    var body: some View {
        let data = heatmap ? days : Array(days.suffix(30))
        let rows = heatmap ? 7 : 1
        let calendar = Calendar.current
        let offset = heatmap ? (calendar.component(.weekday, from: data.first?.date ?? Date()) - calendar.firstWeekday + 7) % 7 : 0
        let columns = max(1, (data.count + offset + rows - 1) / rows)
        let maximum = max(60, data.lazy.map(\.seconds).max() ?? 0)
        let title = heatmap ? "Active time · Last 365 days" : "Active time · Last 30 days"
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geo in
                let col = geo.size.width / CGFloat(columns)
                let row = geo.size.height / CGFloat(rows)
                Canvas { context, _ in
                    for (i, day) in data.enumerated() {
                        let value = day.seconds / maximum
                        let w = max(1, col - min(3, col * 0.2))
                        let h = heatmap ? row - 2 : max(3, row * value)
                        let x = CGFloat((i + offset) / rows) * col
                        let y = heatmap ? CGFloat((i + offset) % rows) * row : row - h
                        let rect = CGRect(x: x, y: y, width: w, height: h)
                        let color = day.seconds == 0 ? WorkspaceStyle.stroke : WorkspaceStyle.mint.opacity(heatmap ? 0.22 + 0.78 * sqrt(value) : 0.8)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(hovered == i ? WorkspaceStyle.ink : color))
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case let .active(point) = phase, col > 0, row > 0 {
                        let i = Int(point.x / col) * rows + Int(point.y / row) - offset
                        hovered = data.indices.contains(i) ? i : nil
                    } else { hovered = nil }
                }
            }.frame(height: heatmap ? 84 : 40)
            HStack(spacing: 4) {
                if let i = hovered, data.indices.contains(i) {
                    Text(data[i].date, format: .dateTime.weekday().month().day().year())
                    Text("· " + StatsStyle.duration(data[i].seconds))
                } else {
                    Text(title)
                }
                Spacer(minLength: 0)
                if heatmap {
                    Text("Less")
                    ForEach(1...4, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2).fill(WorkspaceStyle.mint.opacity(Double(i) / 4)).frame(width: 9, height: 9)
                    }
                    Text("More")
                }
            }
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .accessibilityValue(StatsStyle.duration(data.reduce(0) { $0 + $1.seconds }))
    }
}
