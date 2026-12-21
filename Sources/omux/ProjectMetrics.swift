import Foundation
import OmuxCore

enum ProjectPeriod: String, CaseIterable, Identifiable {
    case today = "Today", week = "This week", month = "This month", recent = "Last 30 days", all = "All time"
    var id: Self { self }

    func start(today: Date, calendar: Calendar) -> Date {
        switch self {
        case .today: return today
        case .week: return calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        case .month: return calendar.dateInterval(of: .month, for: today)?.start ?? today
        case .recent: return calendar.date(byAdding: .day, value: -29, to: today) ?? today
        case .all: return .distantPast
        }
    }
}

/// Retain only numeric aggregates. Changing the period is one dictionary lookup.
struct ProjectMetrics: Sendable {
    struct Usage: Sendable {
        var seconds: TimeInterval = 0
        var sessions = 0
        var tokens: Int?

        mutating func addTokens(_ count: Int) {
            let (sum, overflow) = (tokens ?? 0).addingReportingOverflow(count)
            tokens = overflow ? Int.max : sum
        }
    }
    struct Totals: Sendable {
        var usage = Usage()
        var providers: [String: Usage] = [:]
        var commits = 0
        var added = 0
        var deleted = 0
        var days = 0
    }
    struct Day: Sendable {
        let date: Date
        let seconds: TimeInterval
    }

    let updated: Date
    let hasGit: Bool
    let hasHistory: Bool
    let periods: [ProjectPeriod: Totals]
    let calendarDays: [Day]

    init(sessions: [ProjectHistorySession]?, git: [ProjectGitDay]?, now: Date = Date(), calendar: Calendar = .current) {
        updated = now
        hasGit = git != nil
        hasHistory = sessions != nil
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let conversations = sessions ?? []
        let daily = WorkStats.perDay(WorkStats.union(conversations.flatMap(\.spans)), calendar: calendar)
        // The calendar is bounded to one year even when All time spans many years.
        calendarDays = (-364...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            return Day(date: date, seconds: daily[date] ?? 0)
        }
        let byAgent = Dictionary(grouping: conversations, by: \.provider)
        var results: [ProjectPeriod: Totals] = [:]
        for period in ProjectPeriod.allCases {
            let from = period.start(today: today, calendar: calendar)
            var result = Totals()
            for (date, seconds) in daily where date >= from && date < tomorrow {
                result.usage.seconds += seconds
                if seconds > 0 { result.days += 1 }
            }
            for day in git ?? [] where day.date >= from && day.date < tomorrow {
                result.commits += day.commits
                result.added += day.added
                result.deleted += day.deleted
            }
            results[period] = result
        }
        for (agent, logs) in byAgent {
            let times = byAgent.count == 1 ? daily : WorkStats.perDay(WorkStats.union(logs.flatMap(\.spans)), calendar: calendar)
            for period in ProjectPeriod.allCases {
                let from = period.start(today: today, calendar: calendar)
                var usage = Usage()
                for (date, seconds) in times where date >= from && date < tomorrow { usage.seconds += seconds }
                for log in logs {
                    if log.spans.contains(where: { $0.end > from && $0.start < tomorrow }) { usage.sessions += 1 }
                    for day in log.tokens where day.day >= from && day.day < tomorrow {
                        usage.addTokens(day.tokens.total)
                    }
                }
                if usage.sessions > 0 || usage.tokens != nil {
                    results[period]?.providers[agent] = usage
                    results[period]?.usage.sessions += usage.sessions
                    if let count = usage.tokens { results[period]?.usage.addTokens(count) }
                }
            }
        }
        periods = results
    }
}

/// Only the visible project requests history. Retain a small number of snapshots
/// to keep tab switches fast without continuously polling Git or watching agent homes.
actor ProjectMetricsCache {
    static let shared = ProjectMetricsCache()
    private var snapshots: [String: ProjectMetrics] = [:]
    private struct Pending {
        let task: Task<ProjectMetrics, Error>
        var readers = Set<UUID>()
    }
    private var pending: [String: Pending] = [:]
    private let fetch: @Sendable (String) async throws -> ProjectMetrics

    init(fetch: @escaping @Sendable (String) async throws -> ProjectMetrics = { folder in
        async let logs = try? ProjectHistory.shared.sessions(in: folder)
        async let changes = try? ProjectGitActivity.load(in: folder)
        let (history, commits) = await (logs, changes)
        try Task.checkCancellation()
        return ProjectMetrics(sessions: history, git: commits)
    }) {
        self.fetch = fetch
    }

    func snapshot(in folder: String, refresh: Bool = false, now: Date = Date()) async throws -> ProjectMetrics {
        try Task.checkCancellation()
        if !refresh {
            if let hit = cached(folder, now: now) { return hit }
            // Don't scan projects the user just passed through.
            try await Task.sleep(for: .milliseconds(140))
            if let hit = cached(folder, now: now) { return hit }
        }
        // Overlapping views and manual refreshes share one scan. Cancel the
        // underlying Git process and transcript reads when the last view leaves.
        let id = UUID()
        var request = pending[folder] ?? Pending(task: Task(priority: .utility) { try await load(folder) })
        request.readers.insert(id)
        pending[folder] = request
        defer { release(folder, id) }
        return try await withTaskCancellationHandler {
            let result = try await request.task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { await self.release(folder, id) }
        }
    }

    private func cached(_ folder: String, now: Date) -> ProjectMetrics? {
        guard let previous = snapshots[folder], (0..<90).contains(now.timeIntervalSince(previous.updated)),
              Calendar.current.isDate(previous.updated, inSameDayAs: now) else { return nil }
        return previous
    }

    private func release(_ folder: String, _ id: UUID) {
        guard pending[folder]?.readers.remove(id) != nil, pending[folder]?.readers.isEmpty == true else { return }
        pending.removeValue(forKey: folder)?.task.cancel()
    }

    private func load(_ folder: String) async throws -> ProjectMetrics {
        try Task.checkCancellation()
        let new = try await fetch(folder)
        try Task.checkCancellation()
        if snapshots.count >= 12, snapshots[folder] == nil,
           let oldest = snapshots.min(by: { $0.value.updated < $1.value.updated })?.key {
            snapshots[oldest] = nil
        }
        snapshots[folder] = new
        return new
    }
}
