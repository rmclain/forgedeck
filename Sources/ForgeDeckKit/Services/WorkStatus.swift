import Foundation

// `forgedeck status` with no product: what is being worked on across the portfolio, short enough to read on a phone
// (in a remote Claude session, for one). Plans come from portfolio.json; what each agent is doing right now comes from
// overseer.json, which the app writes while it is open. With the app closed, the plans still show, marked not live.

public struct WorkStatus: Codable, Hashable, Sendable {
    public struct Plan: Codable, Hashable, Sendable {
        public var product: String
        public var slug: String
        public var plan: String
        public var planID: UUID
        /// The current task's place among the plan's chosen tasks, counted from 1, and how many there are.
        public var taskNumber: Int
        public var taskCount: Int
        public var done: Int
        public var stepID: String
        public var stepTitle: String
        /// The agent on it, its state in words, and the reason, from the app. nil when no agent runs the task.
        public var agent: String?
        public var state: String?
        public var detail: String?
        public var since: Date?
        public var autoContinue: Bool
        /// When the agent's terminal last printed anything.
        public var lastOutput: Date?
    }

    public struct Session: Codable, Hashable, Sendable {
        public var title: String
        public var agent: String
        public var state: String
        public var since: Date
        public var lastOutput: Date?
    }

    /// When the app last wrote its status, and whether that is recent enough to call the states live.
    public var updated: Date?
    public var live: Bool
    public var plans: [Plan]
    public var sessions: [Session]
    public var queue: [String]
    public var usage: [OverseerStatus.Usage]

    /// The app writes at least once a minute while open; older than this, it is probably closed.
    public static let staleAfter: TimeInterval = 180

    public static func make(portfolio: Portfolio, overseer: OverseerStatus?, now: Date = .now) -> WorkStatus {
        let live = overseer.map { now.timeIntervalSince($0.written) < staleAfter } ?? false
        let rows = live ? overseer?.rows ?? [] : []
        var plans: [Plan] = []
        var usedRows = Set<Int>()
        for product in portfolio.products where !product.isDemo && !product.isArchived {
            for plan in product.plans ?? [] where plan.phase == .executing {
                let chosen = plan.chosenSteps
                guard let index = chosen.firstIndex(where: { !$0.isDone }) else { continue }
                let step = chosen[index]
                // The task's own row first; a review of the task stands in when the task's agent has stopped.
                // Rows from an app version before plan IDs were written match by product and plan name.
                func mine(_ row: OverseerStatus.Row) -> Bool {
                    row.planID.map { $0 == plan.id } ?? (row.slug == product.slug && row.plan == plan.name && !(row.plan ?? "").isEmpty)
                }
                let rowIndex = rows.indices.first { mine(rows[$0]) && (rows[$0].stepID ?? step.id) == step.id && rows[$0].isReview != true }
                    ?? rows.indices.first { mine(rows[$0]) && rows[$0].isReview != true }
                    ?? rows.indices.first { mine(rows[$0]) }
                if let rowIndex { usedRows.insert(rowIndex) }
                let row = rowIndex.map { rows[$0] }
                plans.append(Plan(product: product.name, slug: product.slug, plan: plan.name, planID: plan.id,
                                  taskNumber: index + 1, taskCount: chosen.count, done: chosen.filter(\.isDone).count,
                                  stepID: step.id, stepTitle: row?.isReview == true ? (row?.task ?? step.title) : step.title,
                                  agent: row?.agent, state: row?.state, detail: row?.detail, since: row?.since,
                                  autoContinue: plan.autoContinue == true, lastOutput: row?.lastOutput))
            }
        }
        // Agents first, then the plans no agent is on; each group by product name.
        plans.sort { ($0.agent == nil ? 1 : 0, $0.product.lowercased()) < ($1.agent == nil ? 1 : 0, $1.product.lowercased()) }
        let sessions = rows.indices.filter { !usedRows.contains($0) && rows[$0].planID == nil && (rows[$0].plan ?? "").isEmpty }.map { i in
            let row = rows[i]
            let title = [row.product, row.task ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return Session(title: title, agent: row.agent, state: row.state, since: row.since, lastOutput: row.lastOutput)
        }
        return WorkStatus(updated: overseer?.written, live: live, plans: plans, sessions: sessions,
                          queue: live ? overseer?.queue ?? [] : [], usage: live ? overseer?.usage ?? [] : [])
    }

    /// Plain text, about 50 characters wide, for a phone screen.
    public func text(now: Date = .now) -> String {
        var lines: [String] = []
        let working = plans.filter { $0.agent != nil }.count + sessions.count
        var head = "\(Brand.name) · " + (working == 0 ? "no agent at work" : "\(working) agent\(working == 1 ? "" : "s") at work")
        if let updated, live { head += " · \(RelativeTime.short(updated, now: now))" }
        lines.append(head)
        if !live {
            lines.append(updated.map { "\(Brand.name) is not running (last seen \(RelativeTime.short($0, now: now))). Plans only, no live states." }
                         ?? "\(Brand.name) has not written agent states yet. Plans only.")
        }
        if plans.isEmpty && sessions.isEmpty { lines.append(""); lines.append("Nothing in progress.") }
        for plan in plans {
            lines.append("")
            lines.append("\(plan.product) · \(Self.clip(plan.plan, 40))")
            lines.append("  Task \(plan.taskNumber)/\(plan.taskCount) · \(Self.clip(plan.stepTitle, 44))")
            if let agent = plan.agent, let state = plan.state {
                let since = plan.since.map { " · " + RelativeTime.compact($0, now: now) } ?? ""
                lines.append("  \(Self.mark(state)) \(state) · \(AgentCatalog.name(agent))\(since)")
                if let output = Self.outputLine(state: state, since: plan.since, lastOutput: plan.lastOutput, now: now) { lines.append("  " + output) }
                if let detail = plan.detail, !detail.isEmpty, detail != state, state != "Working" { lines.append("  " + Self.clip(detail, 120)) }
            } else {
                lines.append(live ? "  ○ No agent running" + (plan.autoContinue ? "" : " · start the next task in \(Brand.name)")
                                  : "  ○ Next up")
            }
            lines.append("  " + Self.bar(done: plan.done, of: plan.taskCount) + " \(plan.done)/\(plan.taskCount) done")
        }
        if !sessions.isEmpty {
            lines.append("")
            lines.append("Other agent sessions")
            for session in sessions {
                lines.append("  \(Self.mark(session.state)) \(Self.clip(session.title, 40))")
                lines.append("    \(session.state) · \(AgentCatalog.name(session.agent)) · \(RelativeTime.compact(session.since, now: now))")
                if let output = Self.outputLine(state: session.state, since: session.since, lastOutput: session.lastOutput, now: now) { lines.append("    " + output) }
            }
        }
        if !queue.isEmpty {
            lines.append("")
            lines.append("Queue: " + queue.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: ", "))
        }
        let left = usage.compactMap { item in item.left.map { "\(AgentCatalog.name(item.agent)) \(Int($0))%" } }
        if !left.isEmpty {
            lines.append("")
            lines.append("Usage left: " + left.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    /// When the terminal last printed, and a warning when that is newer than the state: a task marked Blocked or
    /// waiting whose agent is still printing has moved on, and its state is out of date.
    static func outputLine(state: String, since: Date?, lastOutput: Date?, now: Date) -> String? {
        guard let lastOutput else { return nil }
        let ago = RelativeTime.compact(lastOutput, now: now)
        let quiet = ["Working"].contains(state)
        if !quiet, let since, lastOutput.timeIntervalSince(since) > 60 {
            return "↻ still printing (last output \(ago) ago); the state above may be out of date"
        }
        return "last output \(ago) ago"
    }

    /// A glyph so the state reads at a glance; the words follow it.
    static func mark(_ state: String) -> String {
        switch state.lowercased() {
        case "working": "●"
        case let s where s.contains("waiting") || s.contains("your turn") || s.contains("blocked") || s.contains("idle"): "!"
        case let s where s.contains("usage") || s.contains("paused"): "◐"
        case let s where s.contains("done"): "✓"
        default: "○"
        }
    }

    static func bar(done: Int, of total: Int, width: Int = 12) -> String {
        guard total > 0 else { return "" }
        let filled = min(width, Int((Double(done) / Double(total) * Double(width)).rounded()))
        return "[" + String(repeating: "#", count: filled) + String(repeating: "-", count: width - filled) + "]"
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
