import SwiftUI

/// The limits of the selected session's agent as small nested rings; the tooltip has the numbers.
struct UsageView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var monitor = UsageMonitor.shared
    @ObservedObject private var codex = CodexManager.shared
    @AppStorage(Prefs.usageInterval) private var usageInterval = 300.0

    /// Codex sessions show Codex's limits; every other session shows Claude's, as before.
    private var isCodex: Bool { store.selectedProvider == .codex }
    private var limits: [UsageMonitor.Limit] { isCodex ? codex.limits : monitor.limits }

    var body: some View {
        Button { if isCodex { Task { await codex.refreshUsage() } } else { monitor.refresh() } } label: { rings }
            .buttonStyle(.plain)
            .help(summary)
            .accessibilityLabel("\(name) limits")
            .onAppear { monitor.retain() }
            .onDisappear { monitor.release() }
            .onChange(of: usageInterval) { _, seconds in monitor.schedule(every: seconds) }
            .task(id: isCodex) {
                guard isCodex else { return }
                while !Task.isCancelled {
                    await codex.refreshUsage()
                    try? await Task.sleep(for: .seconds(max(usageInterval, 30)))
                }
            }
    }

    /// One ring a limit, the first outermost, each filled as far as the limit is used.
    private var rings: some View {
        ZStack {
            ForEach(Array(limits.prefix(3).enumerated()), id: \.element.id) { index, limit in
                let inset = CGFloat(index) * 3.5
                Circle().stroke(.primary.opacity(0.1), lineWidth: 2).padding(inset)
                Circle().trim(from: 0, to: max(0.03, CGFloat(min(limit.percent, 100)) / 100))
                    .stroke(limit.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(inset)
            }
            if limits.isEmpty { Circle().stroke(.primary.opacity(0.1), lineWidth: 2) }
        }
        .frame(width: 16, height: 16)
        .padding(7)
        .contentShape(Rectangle())
    }

    private var name: String { isCodex ? "Codex" : "Claude" }

    private var summary: String {
        guard !limits.isEmpty else { return (isCodex ? codex.usageError : monitor.detail ?? monitor.error) ?? "\(name) limits are loading" }
        return name + " limits\n" + limits.map { "\($0.label) \($0.percent)% used" + ($0.resetShort.map { ", resets in \($0)" } ?? "") }.joined(separator: "\n")
    }
}
