import Foundation

// The overseer's rules. ForgeDeck watches the agent sessions it started for plan tasks, tells why one stopped, and
// decides what happens next: continue the task with another agent that has usage left, wait for a reset, or ask
// the person. Everything here is plain rules with no model behind it, so it is cheap, predictable, and tested.
// ForgeMaster (ForgeMaster.swift) is the part that needs judgment, and it only ever suggests.

public struct OverseerSettings: Codable, Hashable, Sendable {
    /// What happens when a task's agent runs out of usage.
    public enum OnLimit: String, CaseIterable, Codable, Sendable {
        case switchAgent = "switch", wait, ask

        public var title: String {
            switch self {
            case .switchAgent: "Continue with another agent"
            case .wait: "Wait for the reset"
            case .ask: "Ask me"
            }
        }
    }

    public struct QueueItem: Codable, Hashable, Sendable, Identifiable {
        public var id: UUID { planID }
        public var productID: UUID
        public var planID: UUID
        public var added: Date
        public init(productID: UUID, planID: UUID, added: Date = .now) {
            self.productID = productID
            self.planID = planID
            self.added = added
        }
    }

    public var onLimit = OnLimit.switchAgent.rawValue
    /// Agents to hand a task to, first choice first. Only installed ones are used.
    public var failoverOrder = ["claude", "codex", "agy", "grok", "gemini", "opencode"]
    /// An agent is picked only when every window it reports has at least this share left.
    public var minimumLeft = 20.0
    /// How many times one task may move to another agent before ForgeDeck leaves it to the person.
    public var maxSwitches = 2
    /// Run the product's check command after a task reports completed, before the plan moves on.
    public var verifyTasks = true
    /// Have a different agent review each finished task's changes, without asking. Off by default: the person presses
    /// Review on a finished task. Stored under a new key, so the old always-on `reviewTasks` does not carry over.
    public var reviewTasks = false
    /// Let ForgeMaster answer a stopped task's question from decisions already made.
    public var answerFromMemory = true
    /// When a plan has Continue Automatically on and ForgeMaster cannot answer from memory, hand off questions,
    /// test requests, or verification checks to another agent instead of stalling on the person.
    public var autoHelper = true
    /// When a plan is ready, have another agent critique it for the people who will use it: players, users, developers.
    /// Off by default: the person asks for a critique from the plan. Stored under a new key, so the old always-on
    /// `critiquePlans` does not carry over.
    public var critiquePlans = false
    /// ForgeMaster's cheap model.
    public var forgeMasterProgram = "claude"
    public var forgeMasterModel = "haiku"
    /// ForgeMaster runs at most this many times a day.
    public var dailyWakeLimit = 40
    /// Plans to run one after another, overnight or whenever the queue starts.
    public var queue: [QueueItem] = []
    /// When the queue starts. nil with `queueActive`: now.
    public var queueStartsAt: Date?
    public var queueActive = false
    /// How many products the queue runs at once.
    public var queueParallel = 1
    /// What each agent may do without asking when ForgeDeck starts it for hands-off work, by program. Missing: ask.
    public var agentAccess: [String: String] = [:]

    public init() {}

    public func access(for program: String) -> AgentAccess { agentAccess[program].flatMap(AgentAccess.init(rawValue:)) ?? .ask }

    public var limitAction: OnLimit { OnLimit(rawValue: onLimit) ?? .switchAgent }

    enum CodingKeys: String, CodingKey {
        case onLimit, failoverOrder, minimumLeft, maxSwitches, verifyTasks, reviewTasks = "autoReviewTasks", answerFromMemory, autoHelper, critiquePlans = "autoCritiquePlans", forgeMasterProgram,
             forgeMasterModel, dailyWakeLimit, queue, queueStartsAt, queueActive, queueParallel, agentAccess
    }

    /// Every key is optional, so settings written by an older or newer build still load.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OverseerSettings()
        onLimit = try c.decodeIfPresent(String.self, forKey: .onLimit) ?? d.onLimit
        failoverOrder = try c.decodeIfPresent([String].self, forKey: .failoverOrder) ?? d.failoverOrder
        minimumLeft = min(90, max(0, try c.decodeIfPresent(Double.self, forKey: .minimumLeft) ?? d.minimumLeft))
        maxSwitches = min(5, max(0, try c.decodeIfPresent(Int.self, forKey: .maxSwitches) ?? d.maxSwitches))
        verifyTasks = try c.decodeIfPresent(Bool.self, forKey: .verifyTasks) ?? d.verifyTasks
        reviewTasks = try c.decodeIfPresent(Bool.self, forKey: .reviewTasks) ?? d.reviewTasks
        answerFromMemory = try c.decodeIfPresent(Bool.self, forKey: .answerFromMemory) ?? d.answerFromMemory
        autoHelper = try c.decodeIfPresent(Bool.self, forKey: .autoHelper) ?? d.autoHelper
        critiquePlans = try c.decodeIfPresent(Bool.self, forKey: .critiquePlans) ?? d.critiquePlans
        forgeMasterProgram = try c.decodeIfPresent(String.self, forKey: .forgeMasterProgram) ?? d.forgeMasterProgram
        forgeMasterModel = try c.decodeIfPresent(String.self, forKey: .forgeMasterModel) ?? d.forgeMasterModel
        dailyWakeLimit = min(500, max(0, try c.decodeIfPresent(Int.self, forKey: .dailyWakeLimit) ?? d.dailyWakeLimit))
        queue = try c.decodeIfPresent([QueueItem].self, forKey: .queue) ?? []
        queueStartsAt = try c.decodeIfPresent(Date.self, forKey: .queueStartsAt)
        queueActive = try c.decodeIfPresent(Bool.self, forKey: .queueActive) ?? false
        queueParallel = min(4, max(1, try c.decodeIfPresent(Int.self, forKey: .queueParallel) ?? 1))
        agentAccess = (try? c.decodeIfPresent([String: String].self, forKey: .agentAccess)) ?? [:]
    }

    /// The agents in failover order, with every known agent present once: one missing from the saved order goes last.
    public var order: [String] {
        var seen = Set<String>()
        let known = AgentCatalog.all.map(\.program)
        return (failoverOrder + known).filter { known.contains($0) && seen.insert($0).inserted }
    }
}

extension AppSettings {
    /// The overseer's settings, with defaults when never set.
    public var overseerSettings: OverseerSettings {
        get { overseer ?? OverseerSettings() }
        set { overseer = newValue }
    }
}

// MARK: Why a session stopped

/// What an agent session working on a plan task is doing, as far as ForgeDeck can tell. Words first: every state
/// has a title a person can read without the color.
public enum AgentState: Hashable, Sendable {
    case working
    /// The agent wrote a checkpoint saying the task is done.
    case completed
    /// The agent paused at a clean point because its context ran low.
    case paused
    /// The agent says only the person can go on, and why.
    case blocked(String)
    /// The agent stopped at its usage limit. The reset time when the agent or its usage window said one.
    case outOfUsage(resetsAt: Date?)
    /// Running, idle at its prompt, and the last thing it wrote looks like a question.
    case waitingOnYou(String)
    /// Running and idle at its prompt with no report: it may have finished a turn without writing its checkpoint.
    case idle
    /// A session outside a plan, idle at its prompt: it finished its turn and the next message is the person's.
    case yourTurn
    /// The process ended without a report.
    case stopped(String)

    public var title: String {
        switch self {
        case .working: "Working"
        case .completed: "Reported done"
        case .paused: "Paused, context full"
        case .blocked: "Blocked"
        case .outOfUsage: "Out of usage"
        case .waitingOnYou: "Waiting on you"
        case .idle: "Idle, no report"
        case .yourTurn: "Your turn"
        case .stopped: "Stopped"
        }
    }

    public var tone: Tone {
        switch self {
        case .working: .accent
        case .completed: .ok
        case .paused, .idle, .yourTurn: .muted
        case .blocked, .waitingOnYou, .outOfUsage: .warn
        case .stopped: .err
        }
    }

    /// The person is the next step.
    public var needsPerson: Bool {
        switch self {
        case .blocked, .waitingOnYou, .idle, .stopped, .yourTurn: true
        default: false
        }
    }

    /// One line on why, for the board and the status file.
    public func detail(now: Date = .now) -> String {
        switch self {
        case .working: return "Working on the task"
        case .completed: return "Its checkpoint says completed"
        case .paused: return "Its checkpoint says paused; a fresh session continues from it"
        case .blocked(let why): return why.isEmpty ? "Its checkpoint says blocked" : why
        case .outOfUsage(let reset):
            guard let reset else { return "Stopped at its usage limit" }
            return reset > now ? "Stopped at its usage limit; resets \(RelativeTime.short(reset, now: now))" : "Stopped at its usage limit; it has reset since"
        case .waitingOnYou(let line): return line.isEmpty ? "Idle at its prompt with a question" : "Asks: " + line
        case .idle: return "Idle at its prompt with no checkpoint since it started"
        case .yourTurn: return "Finished its turn; waiting at its prompt"
        case .stopped(let why): return why
        }
    }
}

/// What the supervisor knows about one task session at one moment.
public struct SessionObservation: Sendable {
    public var isRunning: Bool
    public var exitCode: Int32?
    /// The visible end of the terminal, plain text.
    public var tail: String
    /// Seconds since the terminal's text last changed.
    public var idleSeconds: TimeInterval
    /// The newest checkpoint written for this session's run, if any.
    public var checkpoint: PlanWorkspace.Checkpoint.Status?
    public var checkpointNext: String
    /// The agent's usage windows, when its tool reports them.
    public var windows: [UsageWindow]

    public init(isRunning: Bool, exitCode: Int32? = nil, tail: String, idleSeconds: TimeInterval,
                checkpoint: PlanWorkspace.Checkpoint.Status? = nil, checkpointNext: String = "", windows: [UsageWindow] = []) {
        self.isRunning = isRunning
        self.exitCode = exitCode
        self.tail = tail
        self.idleSeconds = idleSeconds
        self.checkpoint = checkpoint
        self.checkpointNext = checkpointNext
        self.windows = windows
    }
}

public enum StopClassifier {
    /// A session quiet this long is idle, not thinking.
    public static let idleAfter: TimeInterval = 45
    /// Only the last lines count: a limit message scrolled far up is history.
    public static let tailLines = 14

    /// Phrases the agents print when a plan's limit stops them. Specific on purpose: "rate limit" alone also shows up
    /// when an agent writes a rate limiter, so it is not one of them.
    static let limitPhrases = [
        "usage limit", "hit your limit", "limit reached", "limit will reset", "you've reached your", "you have reached your",
        "quota exceeded", "exceeded your current quota", "resource_exhausted", "out of credits", "insufficient credits",
        "credit balance is too low", "upgrade to pro or try again", "weekly limit", "5-hour limit",
    ]

    static let questionEndings = ["?", "(y/n)", "[y/n]", "(yes/no)"]
    static let questionStarts = ["do you want", "would you like", "allow ", "approve", "should i", "shall i", "which ", "1. yes", "❯ 1."]

    public static func lastLines(_ text: String, count: Int = tailLines) -> [String] {
        let lines = Toolbox.stripANSI(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // Agent TUIs draw boxes and rules; a line of only drawing characters says nothing.
        let meaningful = lines.filter { line in line.contains { $0.isLetter || $0.isNumber || $0 == "?" } }
        return Array(meaningful.suffix(count))
    }

    /// The limit line in the tail, if the agent printed one.
    public static func limitLine(in text: String) -> String? {
        lastLines(text).last { line in
            let lower = line.lowercased()
            return limitPhrases.contains { lower.contains($0) }
        }
    }

    /// A window the agent has used up and that has not reset.
    public static func exhausted(_ windows: [UsageWindow], now: Date) -> UsageWindow? {
        windows.filter { ($0.remainingPercent(now: now) ?? 100) < 1 }.min { $0.resetsAt < $1.resetsAt }
    }

    public static func classify(_ o: SessionObservation, now: Date = .now) -> AgentState {
        switch o.checkpoint {
        case .completed, .needsCheck: return .completed
        case .paused: return .paused
        case .blocked: return .blocked(o.checkpointNext)
        default: break
        }
        let quiet = o.idleSeconds >= idleAfter || !o.isRunning
        if quiet, let line = limitLine(in: o.tail) {
            return .outOfUsage(resetsAt: resetTime(in: line, now: now) ?? exhausted(o.windows, now: now)?.resetsAt)
        }
        if !o.isRunning {
            if let window = exhausted(o.windows, now: now) { return .outOfUsage(resetsAt: window.resetsAt) }
            let code = o.exitCode.map { "exited with code \($0)" } ?? "ended"
            return .stopped("The agent \(code) without a report")
        }
        guard quiet else { return .working }
        if let window = exhausted(o.windows, now: now) { return .outOfUsage(resetsAt: window.resetsAt) }
        if let question = question(in: o.tail) { return .waitingOnYou(question) }
        return .idle
    }

    /// The last line when it reads as a question or a permission prompt.
    public static func question(in text: String) -> String? {
        let lines = lastLines(text, count: 6)
        for line in lines.reversed() {
            let lower = line.lowercased()
            if questionEndings.contains(where: { lower.hasSuffix($0) }) || questionStarts.contains(where: { lower.hasPrefix($0) || lower.contains("│ " + $0) }) {
                let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: "│|>❯ \t"))
                return clean.count > 160 ? String(clean.prefix(159)) + "…" : clean
            }
        }
        return nil
    }

    /// The time in "resets 5pm", "reset at 3:05 PM", or "try again at 15:05": the next time it names after `now`.
    public static func resetTime(in line: String, now: Date, calendar: Calendar = .current) -> Date? {
        let pattern = #"(?:resets?|try again)\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*([ap]\.?m\.?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let hourRange = Range(match.range(at: 1), in: line), var hour = Int(line[hourRange]) else { return nil }
        let minute = Range(match.range(at: 2), in: line).flatMap { Int(line[$0]) } ?? 0
        if let suffixRange = Range(match.range(at: 3), in: line) {
            let pm = line[suffixRange].lowercased().hasPrefix("p")
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (pm ? 12 : 0)
        } else if Range(match.range(at: 2), in: line) == nil {
            return nil   // "resets 5" with no minutes and no am/pm is not a time.
        }
        guard (0...23).contains(hour), (0...59).contains(minute),
              let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today)
    }
}

// MARK: Agent sessions outside a plan

/// Every agent running in one of ForgeDeck's terminals, whoever started it: Start Agent, a setup agent, Forge Remote,
/// or `claude` typed into a shell tab. ForgeDeck reads the terminal itself (its process and the text on screen), so
/// nothing depends on the agent reporting in.
public enum SessionWatch {
    /// The agent program a terminal runs: the command it started, or the program in its foreground. nil for anything else.
    public static func program(executable: String, foreground: String?) -> String? {
        let names = [foreground, (executable as NSString).lastPathComponent].compactMap { $0?.lowercased() }
        for name in names {
            if let spec = AgentCatalog.all.first(where: { $0.program == name }) { return spec.program }
            // `grok` is a link to a versioned binary, and macOS reports the binary's name: agent-host-2.0.31-macos-aarch64.
            if name.hasPrefix("agent-host-") { return "grok" }
        }
        return nil
    }

    /// The state of a session that is not a plan task. It writes no checkpoint, so idle at its prompt is the end of
    /// its turn, not a missing report. nil when the agent ended normally: the person quit it, and there is nothing to watch.
    public static func classify(_ o: SessionObservation, now: Date = .now) -> AgentState? {
        var plain = o
        plain.checkpoint = nil
        switch StopClassifier.classify(plain, now: now) {
        case .idle: return .yourTurn
        case .stopped: return nil
        case let state: return state
        }
    }
}

// MARK: Who has usage left

public enum AgentHeadroom {
    /// The agent program a usage panel tool belongs to.
    public static func program(forTool tool: String) -> String? {
        switch tool {
        case "Claude Code": "claude"
        case "Codex": "codex"
        case AgyLimitCheck.toolName: "agy"
        case "OpenCode": "opencode"
        case GrokLimitCheck.toolName: "grok"
        default: nil
        }
    }

    public static func windows(_ program: String, usage: [ToolUsage]) -> [UsageWindow] {
        usage.first { self.program(forTool: $0.tool) == program }?.windows ?? []
    }

    /// The smallest share left across the agent's windows that have not reset. nil: the agent reports no limits.
    public static func left(_ program: String, usage: [ToolUsage], now: Date = .now) -> Double? {
        windows(program, usage: usage).compactMap { $0.remainingPercent(now: now) }.min()
            ?? (windows(program, usage: usage).isEmpty ? nil : 100)
    }

    /// When the agent's tightest window resets: the earliest reset of a window with less than `below` left.
    public static func nextReset(_ program: String, usage: [ToolUsage], below: Double = 100, now: Date = .now) -> Date? {
        windows(program, usage: usage).filter { ($0.remainingPercent(now: now) ?? 100) < below && $0.resetsAt > now }.map(\.resetsAt).max()
    }

    public struct Choice: Hashable, Sendable {
        public var program: String
        /// nil when the agent reports no limits.
        public var left: Double?
        public var reason: String
        public init(program: String, left: Double?, reason: String) {
            self.program = program
            self.left = left
            self.reason = reason
        }
    }

    /// The first agent in the order that is installed, not excluded, and has at least `minimumLeft` everywhere.
    /// Agents that report no limits come after every agent known to have enough.
    public static func pick(order: [String], excluding: Set<String>, installed: Set<String>, usage: [ToolUsage],
                            minimumLeft: Double, now: Date = .now) -> Choice? {
        let candidates = order.filter { installed.contains($0) && !excluding.contains($0) }
        for program in candidates {
            if let left = left(program, usage: usage, now: now), left >= minimumLeft {
                return Choice(program: program, left: left, reason: "\(AgentCatalog.name(program)) has \(Int(left))% left")
            }
        }
        if let unknown = candidates.first(where: { left($0, usage: usage, now: now) == nil }) {
            return Choice(program: unknown, left: nil, reason: "\(AgentCatalog.name(unknown)) reports no limits on this Mac")
        }
        return nil
    }
}

// MARK: What to do about it

public enum Failover {
    public enum Decision: Hashable, Sendable {
        /// Continue the task with this agent.
        case switchTo(AgentHeadroom.Choice)
        /// Start the same task again with the same agent at this time.
        case waitUntil(Date, program: String)
        /// Leave it to the person, with the reason.
        case ask(String)
    }

    /// What to do for a task whose agent ran out of usage.
    public static func decide(action: OverseerSettings.OnLimit, current: String, resetsAt: Date?, switches: Int, settings: OverseerSettings,
                              installed: Set<String>, usage: [ToolUsage], now: Date = .now) -> Decision {
        let reset = resetsAt ?? AgentHeadroom.nextReset(current, usage: usage, below: 1, now: now)
        func wait(_ why: String) -> Decision {
            if let reset, reset > now { return .waitUntil(reset, program: current) }
            return .ask(why + " and \(AgentCatalog.name(current)) gave no reset time")
        }
        switch action {
        case .ask: return .ask("Set to ask when an agent runs out")
        case .wait: return wait("Set to wait for the reset")
        case .switchAgent:
            guard switches < settings.maxSwitches else {
                return .ask("This task already moved to another agent \(switches) time\(switches == 1 ? "" : "s"), the most allowed")
            }
            if let choice = AgentHeadroom.pick(order: settings.order, excluding: [current], installed: installed, usage: usage,
                                               minimumLeft: settings.minimumLeft, now: now) {
                return .switchTo(choice)
            }
            return wait("No other agent has \(Int(settings.minimumLeft))% left")
        }
    }
}

// MARK: Checking a finished task before the plan moves on

/// A finished task's checks: ForgeDeck runs the product's check command, then a different agent reviews the
/// change. Each is recorded on the step for the run it checked, so a new run starts over.
public struct TaskGate: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case running, passed, failed, skipped }

    public var run: UUID
    public var verify: Status?
    public var verifySummary: String?
    public var review: Status?
    public var reviewSummary: String?
    public var reviewer: String?
    public var reviewStarted: Date?

    public init(run: UUID) { self.run = run }

    public enum Next: Hashable, Sendable {
        case verify, review, count, wait
        /// The check command failed: the task goes back to an agent with the output.
        case verifyFailed
    }

    /// The next thing to do for a completed checkpoint of `run`.
    public static func next(_ gate: TaskGate?, run: UUID, verify: Bool, review: Bool) -> Next {
        let gate = gate?.run == run ? gate : nil
        if verify {
            switch gate?.verify {
            case nil: return .verify
            case .running: return .wait
            case .failed: return .verifyFailed
            case .passed, .skipped: break
            }
        }
        if review {
            switch gate?.review {
            case nil: return .review
            case .running: return .wait
            case .passed, .failed, .skipped: break
            }
        }
        return .count
    }

    /// A review that has not reported in this long is skipped, so a plan never waits on it forever.
    public static let reviewTimeout: TimeInterval = 40 * 60

    /// Every check that ran has finished and none failed: the row shows a small mark instead of a line.
    public var allPassed: Bool {
        guard verify != nil || review != nil else { return false }
        let fine: Set<Status?> = [nil, .passed, .skipped]
        return fine.contains(verify) && fine.contains(review)
    }

    /// Short words for the step row.
    public var line: String? {
        var parts: [String] = []
        if let verify, let summary = verifySummary { parts.append(verify == .running ? "Checking…" : summary) }
        if let review, let summary = reviewSummary {
            parts.append(review == .running ? "Review by \(AgentCatalog.name(reviewer ?? "")) running…" : summary)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: Pausing a running task

/// The person pauses a running task: ForgeDeck presses Esc in its terminal, which stops every supported agent's
/// current turn and leaves it at its prompt with its context. Resume types a line that tells it to carry on.
public enum TaskPause {
    public static let interrupt = "\u{1b}"
    public static func resumeLine(task: String) -> String {
        "Resume task \(task) where you stopped: check `git status`, then continue from your last step and update the checkpoint as before."
    }
}

// MARK: The overnight queue

public enum OverseerQueue {
    /// Plans the queue may hold: approved and running, or ready to approve as they are.
    public static func isQueueable(_ plan: FeaturePlan) -> Bool {
        (plan.phase == .executing || plan.phase == .ready) && !plan.chosenSteps.isEmpty && plan.waitingForSkills != true
    }

    /// Whether the queue should be starting work now.
    public static func isDue(_ settings: OverseerSettings, now: Date) -> Bool {
        settings.queueActive && !settings.queue.isEmpty && (settings.queueStartsAt.map { $0 <= now } ?? true)
    }

    /// Items to start now: in queue order, at most `queueParallel` running at once, one per product.
    public static func toStart(_ settings: OverseerSettings, running: Set<UUID>, finished: Set<UUID>, stuck: Set<UUID>) -> [OverseerSettings.QueueItem] {
        var busyProducts = Set(settings.queue.filter { running.contains($0.planID) }.map(\.productID))
        var slots = settings.queueParallel - busyProducts.count
        var out: [OverseerSettings.QueueItem] = []
        for item in settings.queue where slots > 0 && !running.contains(item.planID) && !finished.contains(item.planID)
            && !stuck.contains(item.planID) && !busyProducts.contains(item.productID) {
            out.append(item)
            busyProducts.insert(item.productID)
            slots -= 1
        }
        return out
    }

    /// The next time of day `hour:minute` after `now`: "tonight at 11".
    public static func next(hour: Int, minute: Int = 0, after now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
    }
}

// MARK: Autonomous helper handoff (for Continue Automatically)

/// When an auto-continuing plan task stops to ask a question, ask for a test/check, or wait for input that
/// ForgeMaster cannot answer from memory alone, ForgeDeck hands the question to a helper agent with tools so it can
/// run tests, verify behavior, make pragmatic engineering decisions, and reply to the waiting task autonomously.
/// Hard-boundary human-only actions (secrets, logins, purchases, production deploys) are never auto-answered.
public enum AutoHelper {
    public static let maxRoundsPerRun = 3
    public static let timeout: TimeInterval = 20 * 60

    public enum Action: String, Codable, Hashable, Sendable {
        case answer
        case needsHuman = "needs_human"
    }

    public struct Report: Codable, Hashable, Sendable {
        public var action: Action
        public var text: String
        public var summary: String

        public init(action: Action, text: String, summary: String) {
            self.action = action
            self.text = text
            self.summary = summary
        }
    }

    private static let humanOnlyPhrases: [(phrase: String, reason: String)] = [
        ("credit card", "involves a payment"),
        ("billing", "involves billing"),
        ("purchase", "involves a purchase"),
        ("api key", "asks for an API key or secret"),
        ("secret key", "asks for a secret"),
        ("password", "asks for a password"),
        ("2fa", "requires two-factor authentication"),
        ("two-factor", "requires two-factor authentication"),
        ("sign in to", "requires signing in"),
        ("log in to", "requires logging in"),
        ("deploy to production", "asks to deploy to production"),
        ("publish to app store", "asks to publish a release"),
        ("force push", "asks to force-push"),
        ("unlock the mac", "needs the Mac unlocked"),
        ("unlock your mac", "needs the Mac unlocked"),
        ("unlock the screen", "needs the Mac unlocked"),
        ("screen is locked", "needs the Mac unlocked"),
        ("touching the mouse", "needs the screen to itself"),
        ("manual play test", "needs a play test by hand"),
    ]

    /// Fast pre-check: returns a reason when the question clearly requires the human (never hand off to a helper).
    public static func requiresHuman(_ text: String) -> String? {
        let lower = text.lowercased()
        for item in humanOnlyPhrases where lower.contains(item.phrase) {
            return item.reason
        }
        return nil
    }

    public static func reportRelativePath(plan: FeaturePlan, run: UUID, round: Int) -> String {
        "\(PlanWorkspace.path(plan))/helper-\(String(run.uuidString.prefix(8)).lowercased())-\(round).json"
    }

    public static func readReport(plan: FeaturePlan, run: UUID, round: Int, folder: String) -> Report? {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: reportRelativePath(plan: plan, run: run, round: round)),
              let data = try? Data(contentsOf: url), data.count <= 64 * 1024,
              let report = try? JSONCoding.decoder().decode(Report.self, from: data) else { return nil }
        return report
    }

    public static func removeReport(plan: FeaturePlan, run: UUID, round: Int, folder: String) {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: reportRelativePath(plan: plan, run: run, round: round)) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public static func prompt(plan: FeaturePlan, step: FeaturePlan.Step, question: String, terminalTail: String,
                              reportRelativePath: String, round: Int) -> String {
        let clippedTail = String(terminalTail.suffix(2_500))
        return """
        An autonomous coding agent working on plan **\(plan.name)**, task **\(step.id) — \(step.title)** stopped and asked for input or verification (autonomous helper round \(round) of \(maxRoundsPerRun)).

        **What it asked / why it stopped:**
        \(question)

        **Recent terminal output from the waiting agent:**
        ```
        \(clippedTail)
        ```

        Your job is to unblock it autonomously if safe:
        1. **Hard safety boundary:** If this genuinely requires a human (a purchase/payment, logging into an account, providing a password/API key/secret, deploying to production, publishing a release, or destructive remote data changes), do NOT perform it. Write `{"action": "needs_human", "text": "", "summary": "<why the person must handle this>"}` to `\(reportRelativePath)` and exit.
        2. **Test / check / verify requests:** If the agent asked you to test, verify, build, run a command, or check behavior, actually run those checks/tests in this checkout right now and observe the real output.
        3. **Engineering / UX / implementation questions:** Inspect the repo, `git diff`, and `\(PlanWorkspace.path(plan))/decisions.md` if present, then give a clear, pragmatic decision so the agent can proceed without asking again.
        4. Write `\(reportRelativePath)` (never git-add it) with:
           `{"action": "answer", "text": "<concise direct answer and any test/check results, max 1200 chars>", "summary": "<one-line summary of what you checked or decided>"}`
        5. Once `\(reportRelativePath)` is written, exit immediately.
        """
    }

    public static func replyLine(_ report: Report, helper: String) -> String {
        let clean = report.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        let clipped = clean.count > 1_200 ? String(clean.prefix(1_199)) + "…" : clean
        return "\(Brand.name) helper (\(AgentCatalog.name(helper))) checked and replies: \(clipped) Carry on with the task and update your checkpoint when done."
    }
}
