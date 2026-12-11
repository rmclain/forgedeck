import Foundation

// ForgeMaster: the overseer's judgment, on a cheap model. It runs only when an event needs it (a task stopped with a
// question, or the person asked for sidebar groups), with no tools, in an empty folder, on text ForgeDeck hands it.
// Whatever it says is a suggestion the app checks: an answer must name the decision it came from, and groups are
// shown for the person to accept. It never acts on its own.
//
// The request inbox is how a remote session or the command line asks the overseer for something: like the issue
// inbox, one file per request, which the app reads, checks, and applies as if the person had pressed the button.
// The status file is the other way round: the app writes what its agents are doing, and the CLI reads it.

public enum ForgeMaster {
    /// Agents ForgeMaster can run on: they answer one prompt and exit, with tools off or read-only.
    public static let programs = ["claude", "codex"]

    public static func request(program: URL, model: String?, prompt: String, base: [String: String] = ProcessInfo.processInfo.environment) -> ProcessRequest? {
        let name = program.lastPathComponent
        let model = model?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let folder = FileManager.default.temporaryDirectory
        switch name {
        case "claude":
            var arguments = ["--print", "--output-format", "text", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
                             "--mcp-config", #"{"mcpServers":{}}"#, "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#]
            if let model { arguments += ["--model", model] }
            return ProcessRequest(executable: program, arguments: arguments, workingDirectory: folder, environment: ClaudeLimitCheck.environment(base),
                                  timeout: 90, stdin: Data(prompt.utf8), maxOutputBytes: 200_000)
        case "codex":
            var arguments = ["exec", "--skip-git-repo-check", "--sandbox", "read-only", "--ephemeral"]
            if let model { arguments += ["--model", model] }
            arguments.append("-")
            return ProcessRequest(executable: program, arguments: arguments, workingDirectory: folder, timeout: 120,
                                  stdin: Data(prompt.utf8), maxOutputBytes: 200_000)
        default:
            return nil
        }
    }

    /// The first JSON object in a model's answer, which may come wrapped in prose or a Markdown fence.
    public static func jsonObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
    }

    // MARK: Answering a stopped task from decisions already made

    public struct Source: Hashable, Sendable {
        public var name: String
        public var text: String
        public init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    public struct Answer: Hashable, Sendable {
        public var text: String
        /// Which source it came from, by name.
        public var source: String
    }

    /// Where answers may come from: the task's decisions, the plan's answered questions, decisions.md, and the
    /// product's memory. Each is cut short so the prompt stays small.
    public static func sources(plan: FeaturePlan, step: FeaturePlan.Step, decisionsFile: String?, product: Product) -> [Source] {
        var out: [Source] = []
        if let lines = step.decisionLines { out.append(Source(name: "task \(step.id) decisions", text: lines)) }
        let answered = plan.steps.filter { $0.id != step.id }.compactMap(\.decisionLines).joined(separator: "\n")
        if !answered.isEmpty { out.append(Source(name: "plan decisions", text: String(answered.prefix(4_000)))) }
        if let summary = plan.summary, !summary.isEmpty { out.append(Source(name: "plan summary", text: String(summary.prefix(2_000)))) }
        if let decisionsFile, !decisionsFile.isEmpty { out.append(Source(name: "decisions.md", text: String(decisionsFile.suffix(6_000)))) }
        let memory = (product.memory ?? []).map { "- \($0.text)" }.joined(separator: "\n")
        if !memory.isEmpty { out.append(Source(name: "product memory", text: String(memory.prefix(4_000)))) }
        let notes = (step.overseerNotes ?? []).filter { $0.hasPrefix("Answered") }.joined(separator: "\n")
        if !notes.isEmpty { out.append(Source(name: "earlier answers", text: String(notes.suffix(2_000)))) }
        return out
    }

    public static func answerPrompt(question: String, task: String, sources: [Source]) -> String {
        let blocks = sources.map { "<source name=\"\($0.name)\">\n\($0.text)\n</source>" }.joined(separator: "\n")
        return """
        A coding agent working on a task stopped to ask something. Decide whether the sources below already answer it.
        Answer ONLY from the sources. If they don't settle it clearly, the person must decide: return null.
        Never answer a request for a manual test, a purchase, a login, an account, a secret, a deploy, or a publish: return null.
        The task: \(task)
        The question: \(question)
        \(blocks)
        Reply with one JSON object and nothing else: {"answer": "the answer in one or two sentences" or null, "source": "the source name"}
        """
    }

    /// The answer when it is one, from a source that was given. Anything else is no answer.
    public static func parseAnswer(_ text: String, sources: [Source]) -> Answer? {
        guard let object = jsonObject(in: text), let answer = (object["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !answer.isEmpty, answer.count <= 600, let source = object["source"] as? String,
              sources.contains(where: { $0.name == source }), !Redactor.looksLikeSecret(answer) else { return nil }
        return Answer(text: answer.replacingOccurrences(of: "\n", with: " "), source: source)
    }

    /// The line typed into the task's terminal.
    public static func answerLine(_ answer: Answer) -> String {
        "\(Brand.name) answers from \(answer.source): \(answer.text) Carry on with the task; if this answer doesn't fit what you found, say why in your checkpoint and use status blocked."
    }

    // MARK: Sidebar groups

    public struct GroupProposal: Hashable, Sendable, Identifiable {
        public var id: UUID { productID }
        public var productID: UUID
        public var from: String
        public var to: String
        public init(productID: UUID, from: String, to: String) {
            self.productID = productID
            self.from = from
            self.to = to
        }
    }

    public static func groupPrompt(_ products: [Product]) -> String {
        let lines = products.map { p in
            "- \(p.slug): \(p.name). \(p.tagline.prefix(120)) Stack: \(p.stack.prefix(5).joined(separator: ", ")). Group now: \(p.group). Lifecycle: \(p.lifecycle.rawValue)."
        }.joined(separator: "\n")
        return """
        Organize these software products into sidebar groups for one person who runs them all. Use 2 to 7 short group \
        names (1 to 3 words, like "Client work", "Games", "Internal tools"). Keep a product's current group when it already fits; \
        group by what the products are for, not by language.
        \(lines)
        Reply with one JSON object and nothing else: {"groups": {"product-slug": "Group name"}}
        """
    }

    /// Changes only: products whose group the answer moves. Unknown slugs, demo products, and odd names are dropped.
    public static func parseGroups(_ text: String, products: [Product]) -> [GroupProposal] {
        guard let object = jsonObject(in: text), let groups = object["groups"] as? [String: Any] else { return [] }
        var out: [GroupProposal] = []
        var names = Set<String>()
        for product in products where !product.isDemo {
            guard let raw = groups[product.slug] as? String else { continue }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...40).contains(name.count), !name.contains("\n"), name != product.group else { continue }
            names.insert(name)
            out.append(GroupProposal(productID: product.id, from: product.group, to: name))
        }
        return names.count <= 7 ? out : []
    }

    /// Groups as the person accepted them.
    public static func apply(_ proposals: [GroupProposal], to portfolio: inout Portfolio) -> Int {
        var changed = 0
        for proposal in proposals {
            guard let index = portfolio.products.firstIndex(where: { $0.id == proposal.productID }), !portfolio.products[index].isDemo else { continue }
            portfolio.products[index].group = proposal.to
            changed += 1
        }
        return changed
    }

    // MARK: How often it runs

    /// Runs today and the limit: ForgeMaster runs only while `count < limit`.
    public struct WakeBudget: Codable, Hashable, Sendable {
        public var day: String
        public var count: Int

        public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }

        public init(day: String, count: Int) {
            self.day = day
            self.count = count
        }

        public func used(on date: Date) -> Int { day == Self.dayKey(date) ? count : 0 }

        public func allows(limit: Int, on date: Date) -> Bool { used(on: date) < limit }

        public func spending(on date: Date) -> WakeBudget { WakeBudget(day: Self.dayKey(date), count: used(on: date) + 1) }
    }
}

// MARK: Requests from a remote session or the command line

public enum OverseerInbox {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Continue the product's current task with `agent`.
        case switchAgent = "switch"
        /// Add the product's plan (`plan`, else its newest runnable one) to the queue.
        case queue
        /// Start the queue, at `at` if given.
        case startQueue = "start-queue"
        /// Suggest sidebar groups: `groups` maps product slugs to group names. Shown for the person to accept.
        case groups
        /// Type `text` into the product's running task session, as an answer.
        case answer
    }

    public struct Request: Codable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var kind: Kind
        public var product: String?
        public var plan: UUID?
        public var agent: String?
        public var at: Date?
        public var groups: [String: String]?
        public var text: String?
        public var created = Date.now
        /// "cli" or "remote".
        public var source = "cli"

        public init(kind: Kind, product: String? = nil, plan: UUID? = nil, agent: String? = nil, at: Date? = nil,
                    groups: [String: String]? = nil, text: String? = nil, source: String = "cli") {
            self.kind = kind
            self.product = product
            self.plan = plan
            self.agent = agent
            self.at = at
            self.groups = groups
            self.text = text
            self.source = source
        }

        /// What is wrong with it before it reaches the app, or nil.
        public var problem: String? {
            switch kind {
            case .switchAgent:
                if product?.isEmpty ?? true { return "Name the product." }
                if AgentCatalog.spec(agent ?? "") == nil { return "Name an agent: " + AgentCatalog.all.map(\.program).joined(separator: ", ") + "." }
            case .queue:
                if product?.isEmpty ?? true { return "Name the product." }
            case .startQueue: break
            case .groups:
                guard let groups, !groups.isEmpty else { return "Give at least one product=Group pair." }
                if groups.values.contains(where: { $0.isEmpty || $0.count > 40 || $0.contains("\n") }) { return "Group names are 1 to 40 characters on one line." }
            case .answer:
                if product?.isEmpty ?? true { return "Name the product." }
                let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if text.isEmpty || text.count > 2_000 { return "The answer is 1 to 2,000 characters." }
                if Redactor.looksLikeSecret(text) { return "The answer looks like it holds a secret. Secrets go through the Secrets Vault." }
            }
            return nil
        }
    }

    public struct Pending: Hashable, Sendable {
        public var url: URL
        public var request: Request
    }

    public static func directory(_ location: StoreLocation) -> URL {
        location.directory.appending(path: "inbox/requests", directoryHint: .isDirectory)
    }

    /// Queues a request for the app. Written under a temporary name and renamed, so the app never reads half a file.
    public static func add(_ request: Request, location: StoreLocation) throws {
        if let problem = request.problem { throw InboxError.invalid(problem) }
        let folder = directory(location)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "\(request.created.timeIntervalSince1970)-\(request.id.uuidString)"
        let temporary = folder.appending(path: ".\(name).tmp")
        try JSONCoding.encoder(pretty: false).encode(request).write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try FileManager.default.moveItem(at: temporary, to: folder.appending(path: "\(name).json"))
    }

    public enum InboxError: Error, CustomStringConvertible {
        case invalid(String)
        public var description: String { switch self { case .invalid(let why): why } }
    }

    /// Requests waiting, oldest first, and files that could not be read.
    public static func pending(_ location: StoreLocation) -> (items: [Pending], unreadable: [URL]) {
        let folder = directory(location)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        var items: [Pending] = [], unreadable: [URL] = []
        let decoder = JSONCoding.decoder()
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = folder.appending(path: name)
            if let data = try? Data(contentsOf: url), data.count <= 64 * 1024, let request = try? decoder.decode(Request.self, from: data),
               request.problem == nil {
                items.append(Pending(url: url, request: request))
            } else {
                unreadable.append(url)
            }
        }
        return (items.sorted { $0.request.created < $1.request.created }, unreadable)
    }

    public static func stamp(_ location: StoreLocation) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: directory(location).path))?[.modificationDate] as? Date
    }

    public static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: What the agents are doing, for the CLI

public struct OverseerStatus: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public var product: String
        public var slug: String
        public var plan: String?
        public var task: String?
        public var agent: String
        public var state: String
        public var detail: String
        public var since: Date
        public var agentLeft: Double?
        /// The plan and step the row is on, so `forgedeck status` can count the plan's tasks. Optional: older files lack them.
        public var planID: UUID?
        public var stepID: String?
        /// A plan task's review, or an agent session outside any plan.
        public var isReview: Bool?
        public var isSession: Bool?
        /// When the agent's terminal last printed anything. A state like Blocked can be old while the agent works on.
        public var lastOutput: Date?

        public init(product: String, slug: String, plan: String?, task: String?, agent: String, state: String, detail: String,
                    since: Date, agentLeft: Double?, planID: UUID? = nil, stepID: String? = nil, isReview: Bool? = nil, isSession: Bool? = nil,
                    lastOutput: Date? = nil) {
            self.lastOutput = lastOutput
            self.planID = planID
            self.stepID = stepID
            self.isReview = isReview
            self.isSession = isSession
            self.product = product
            self.slug = slug
            self.plan = plan
            self.task = task
            self.agent = agent
            self.state = state
            self.detail = detail
            self.since = since
            self.agentLeft = agentLeft
        }
    }

    public struct Usage: Codable, Hashable, Sendable {
        public var agent: String
        public var left: Double?
        public var resets: Date?
        public init(agent: String, left: Double?, resets: Date?) {
            self.agent = agent
            self.left = left
            self.resets = resets
        }
    }

    public var written: Date
    public var rows: [Row]
    public var usage: [Usage]
    public var queue: [String]
    public var queueStarts: Date?
    public var queueActive: Bool
    public var recent: [String]

    public init(written: Date, rows: [Row], usage: [Usage], queue: [String], queueStarts: Date?, queueActive: Bool, recent: [String]) {
        self.written = written
        self.rows = rows
        self.usage = usage
        self.queue = queue
        self.queueStarts = queueStarts
        self.queueActive = queueActive
        self.recent = recent
    }

    public static func url(_ location: StoreLocation) -> URL { location.directory.appending(path: "overseer.json") }

    public func write(_ location: StoreLocation) throws {
        try JSONCoding.encoder(pretty: true).encode(self).write(to: Self.url(location), options: .atomic)
    }

    public static func read(_ location: StoreLocation) -> OverseerStatus? {
        guard let data = try? Data(contentsOf: url(location)) else { return nil }
        return try? JSONCoding.decoder().decode(OverseerStatus.self, from: data)
    }

    /// For `forgedeck agents`.
    public func text(now: Date = .now) -> String {
        var lines: [String] = []
        let age = now.timeIntervalSince(written)
        lines.append("Agents as of \(RelativeTime.short(written, now: now))" + (age > 300 ? " (ForgeDeck may not be running)" : ""))
        if rows.isEmpty { lines.append("  No plan task is running.") }
        for row in rows {
            let task = [row.plan, row.task].compactMap { $0 }.joined(separator: " › ")
            lines.append("  \(row.product)\(task.isEmpty ? "" : " · " + task)")
            lines.append("    \(AgentCatalog.name(row.agent)) · \(row.state) · \(row.detail) · since \(RelativeTime.short(row.since, now: now))")
        }
        if !usage.isEmpty {
            lines.append("Usage left")
            for item in usage {
                let left = item.left.map { "\(Int($0))%" } ?? "not reported"
                lines.append("  \(AgentCatalog.name(item.agent)): \(left)" + (item.resets.map { ", resets \(RelativeTime.short($0, now: now))" } ?? ""))
            }
        }
        if !queue.isEmpty {
            let when = queueActive ? (queueStarts.map { $0 > now ? "starts \(RelativeTime.short($0, now: now))" : "running" } ?? "running") : "not started"
            lines.append("Queue (\(when))")
            for (n, item) in queue.enumerated() { lines.append("  \(n + 1). \(item)") }
        }
        if !recent.isEmpty {
            lines.append("Recent")
            for line in recent.suffix(8) { lines.append("  " + line) }
        }
        return lines.joined(separator: "\n")
    }
}
