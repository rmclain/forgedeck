import Foundation

/// App-owned task definitions and agent-owned reports. No conversation transcript is required to resume.
public enum PlanWorkspace {
    public static let importInstructions = """
    Convert our feature brief into an implementation plan. Return only a JSON object, without Markdown fences:
    {"title":"Feature title","summary":"Short approach and essential constraints","steps":[{"id":"1","title":"Task title","detail":"Scope, dependencies on earlier tasks, and explicit testable acceptance criteria","files":["relative/path.swift"],"optional":false}],"questions":[],"risks":[]}
    Use 1–30 tasks in dependency order, each independently verifiable and small enough for one agent session (one context window): one area of the code and a handful of files. Put cross-task constraints in the summary and task-specific requirements in detail. Title limit 200 characters, summary 2,000, detail 1,500 per task, at most 20 relative files per task. Ask clarifying questions before producing the final plan if necessary. Preserve every requirement; explicitly flag scope that cannot fit. Do not implement code.
    \(FeaturePlans.planningStepRule)
    \(FeaturePlans.planningSelfReview)
    """
    public static let root = ".forgedeck/plans"
    public static let maxBriefCharacters = 250_000

    public struct Checkpoint: Codable, Hashable, Sendable {
        public enum Status: String, Codable, Sendable {
            case working, blocked, paused, completed
            /// The work is finished; only a check the person has to do is left.
            case needsCheck = "needs_check"
        }
        public var plan: UUID
        public var revision: String
        public var task: String
        public var run: UUID
        public var status: Status
        public var summary: String
        public var changedFiles: [String]
        public var checks: [String]
        public var unverified: [String]
        public var blockers: [String]
        public var nextAction: String
        /// Tasks to add after this one, and edits to later tasks, that the agent found it needs. ForgeDeck applies each once.
        public var planChanges: PlanChanges?
        /// With needs_check: the one command that settles the check, when there is one.
        public var checkCommand: String?

        public init(plan: UUID, revision: String, task: String, run: UUID, status: Status, summary: String, changedFiles: [String] = [],
                    checks: [String] = [], unverified: [String] = [], blockers: [String] = [], nextAction: String = "", planChanges: PlanChanges? = nil,
                    checkCommand: String? = nil) {
            self.plan = plan; self.revision = revision; self.task = task; self.run = run; self.status = status; self.summary = summary
            self.changedFiles = changedFiles; self.checks = checks; self.unverified = unverified; self.blockers = blockers; self.nextAction = nextAction
            self.planChanges = planChanges; self.checkCommand = checkCommand
        }

        enum CodingKeys: String, CodingKey { case plan, revision, task, run, status, summary, changedFiles, checks, unverified, blockers, nextAction, planChanges, checkCommand }

        /// Agents write lists in more than one shape: plain strings, or objects such as {"command": …, "result": …}.
        /// Both are read as text, so a finished task is not lost to a format detail.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plan = try c.decode(UUID.self, forKey: .plan)
            revision = try c.decode(String.self, forKey: .revision)
            task = try c.decode(String.self, forKey: .task)
            run = try c.decode(UUID.self, forKey: .run)
            status = try c.decode(Status.self, forKey: .status)
            summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
            nextAction = try c.decodeIfPresent(String.self, forKey: .nextAction) ?? ""
            func list(_ key: CodingKeys) throws -> [String] {
                (try c.decodeIfPresent([TextItem].self, forKey: key) ?? []).map(\.text).filter { !$0.isEmpty }
            }
            changedFiles = try list(.changedFiles)
            checks = try list(.checks)
            unverified = try list(.unverified)
            blockers = try list(.blockers)
            // Changes that can't be read are dropped rather than costing the task its report.
            planChanges = try? c.decodeIfPresent(PlanChanges.self, forKey: .planChanges)
            checkCommand = try? c.decodeIfPresent(String.self, forKey: .checkCommand)
        }
    }

    /// One list entry as text: a string, a number, or an object. An object reads as "command: result" when it has
    /// those keys, else as its values in key order.
    struct TextItem: Decodable {
        var text: String

        struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            if let single = try? decoder.singleValueContainer() {
                if let string = try? single.decode(String.self) { text = string.trimmingCharacters(in: .whitespacesAndNewlines); return }
                if let number = try? single.decode(Double.self) { text = String(number); return }
                if let flag = try? single.decode(Bool.self) { text = String(flag); return }
            }
            let object = try decoder.container(keyedBy: AnyKey.self)
            var values: [String: String] = [:]
            for key in object.allKeys {
                if let string = try? object.decode(String.self, forKey: key) { values[key.stringValue] = string }
                else if let number = try? object.decode(Double.self, forKey: key) { values[key.stringValue] = String(number) }
                else if let flag = try? object.decode(Bool.self, forKey: key) { values[key.stringValue] = String(flag) }
            }
            let lead = ["command", "check", "name", "file", "path", "criterion", "item"].first { values[$0] != nil }
            let tail = ["result", "outcome", "status", "reason", "detail", "note"].first { values[$0] != nil }
            if let lead {
                text = [values[lead], tail.flatMap { values[$0] }].compactMap { $0 }.joined(separator: ": ")
            } else {
                text = values.keys.sorted().compactMap { values[$0] }.joined(separator: " · ")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// A checkpoint file the agent wrote for a dispatched task that ForgeDeck can't use, and why.
    public struct CheckpointProblem: Hashable, Sendable {
        public var plan: UUID
        public var task: String
        public var problem: String
        public var written: Date
        public init(plan: UUID, task: String, problem: String, written: Date) {
            self.plan = plan; self.task = task; self.problem = problem; self.written = written
        }
    }

    public struct Report: Hashable, Sendable {
        public var checkpoint: Checkpoint
        public var written: Date
        public var checkoutPath: String
        public init(checkpoint: Checkpoint, written: Date, checkoutPath: String) {
            self.checkpoint = checkpoint; self.written = written; self.checkoutPath = checkoutPath
        }
    }

    public static func path(_ plan: FeaturePlan) -> String { root + "/" + plan.id.uuidString }
    public static func revision(_ plan: FeaturePlan) -> String { String(plan.requestedAt.timeIntervalSince1970) }
    public static func taskName(_ step: FeaturePlan.Step) -> String { "task-\(step.id).md" }
    public static func checkpointPaths(_ plan: FeaturePlan) -> [String] {
        plan.steps.map { path(plan) + "/checkpoints/task-\($0.id).json" }
    }

    /// Reject symlinks at every component before reading or writing agent-controlled paths.
    static func safeURL(folder: String, relative: String) throws -> URL {
        guard FeaturePlans.isRelativePath(relative), !relative.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        for component in relative.split(separator: "/") {
            url.append(path: String(component))
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        return url
    }

    static func write(_ data: Data, folder: String, relative: String) throws {
        let url = try safeURL(folder: folder, relative: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func save(_ plan: FeaturePlan, folder: String) throws {
        let base = path(plan)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(Data(plan.request.utf8), folder: folder, relative: base + "/brief.md")
        try write(encoder.encode(plan), folder: folder, relative: base + "/plan.json")
        let decisions = try safeURL(folder: folder, relative: base + "/decisions.md")
        if !FileManager.default.fileExists(atPath: decisions.path) {
            try write(Data("# Decisions\n\nRecord decisions affecting later tasks in checkpoint summaries. ForgeDeck owns this file.\n".utf8), folder: folder, relative: base + "/decisions.md")
        }
        for step in plan.steps {
            guard validID(step.id) else { throw CocoaError(.fileWriteInvalidFileName) }
            let text = """
            # \(step.title)

            Plan: \(plan.id.uuidString)
            Revision: \(revision(plan))
            Task: \(step.id)
            Status: \(step.needsCheck ? "built; waiting for the person's check" : step.isDone ? "reported complete" : step.isSkipped ? "deferred" : "pending")

            ## Feature summary
            \(plan.summary ?? plan.name)

            ## Scope and acceptance criteria
            \(step.detail ?? "Read the relevant code and establish verifiable acceptance criteria before changing it.")

            ## Relevant files
            \((step.files ?? []).joined(separator: "\n"))

            ## Review notes
            \(step.note ?? "None.")

            ## Decisions
            \(step.decisionLines ?? "None asked. Make reasonable choices and record them in your checkpoint summary.")
            """
            try write(Data(text.utf8), folder: folder, relative: base + "/tasks/" + taskName(step))
        }
        let checkpoints = try safeURL(folder: folder, relative: base + "/checkpoints")
        try FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 20 && id != "." && id != ".." && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    struct Dispatch: Codable {
        var run: UUID
        var revision: String
        var started: Date
        /// HEAD when the task started, so a reviewer can read the task's whole change. Optional: older files lack it.
        var base: String?
        /// The agent the run started with.
        var agent: String?
    }

    /// Records the dispatch and writes the task's full prompt next to it, so a running agent can be pointed at it in one line.
    public static func prepareTask(_ plan: FeaturePlan, step: FeaturePlan.Step, folder: String, note: String? = nil,
                                   base: String? = nil, agent: String? = nil) throws -> UUID {
        guard validID(step.id), !step.isDone, !step.isSkipped else { throw CocoaError(.fileWriteInvalidFileName) }
        let run = UUID()
        try write(JSONEncoder().encode(Dispatch(run: run, revision: revision(plan), started: .now, base: base, agent: agent)), folder: folder,
                  relative: path(plan) + "/dispatch/task-" + step.id + ".json")
        try write(Data(taskPrompt(plan, step: step, run: run, note: note).utf8), folder: folder, relative: promptPath(plan, step: step))
        return run
    }

    /// Where `prepareTask` writes the task's prompt, relative to the project folder.
    public static func promptPath(_ plan: FeaturePlan, step: FeaturePlan.Step) -> String {
        path(plan) + "/dispatch/task-" + step.id + ".md"
    }

    /// One line that hands the next task to an agent already running in a terminal. It starts a fresh context
    /// for the task and points at the prompt file, which holds the run ID and the checkpoint format.
    public static func taskLine(_ plan: FeaturePlan, step: FeaturePlan.Step) -> String {
        let title = step.title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return "Next ForgeDeck task \(step.id) — \(title). The previous task is finished; set it aside. "
            + "Read `\(promptPath(plan, step: step))` and follow it exactly: it has this task's run ID and checkpoint format. "
            + "Work only on task \(step.id) and stop when its checkpoint is written."
    }

    public static func read(_ product: Product) -> [Report] { inspect(product).reports }

    /// Every usable checkpoint, and a reason for each file written for a dispatched task that can't be used.
    public static func inspect(_ product: Product) -> (reports: [Report], problems: [CheckpointProblem]) {
        var reports: [Report] = []
        var problems: [CheckpointProblem] = []
        for checkout in product.checkouts {
            for plan in product.plans ?? [] {
                for (step, relative) in zip(plan.steps, checkpointPaths(plan)) where validID(step.id) && !step.isSkipped {
                    switch check(plan: plan, step: step, relative: relative, folder: checkout.path) {
                    case .none: continue
                    case .report(let report): reports.append(report)
                    case .problem(let problem, let written):
                        problems.append(CheckpointProblem(plan: plan.id, task: step.id, problem: problem, written: written))
                    }
                }
            }
        }
        return (reports.sorted { $0.written < $1.written }, problems.sorted { $0.written < $1.written })
    }

    enum Outcome { case none, report(Report), problem(String, Date) }

    static func check(plan: FeaturePlan, step: FeaturePlan.Step, relative: String, folder: String) -> Outcome {
        guard let url = try? safeURL(folder: folder, relative: relative),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let written = attrs[.modificationDate] as? Date, written >= plan.requestedAt else { return .none }
        // Only a task ForgeDeck dispatched, and a file written after it started, is the agent's report for it.
        guard let dispatchURL = try? safeURL(folder: folder, relative: path(plan) + "/dispatch/task-" + step.id + ".json"),
              let dispatchData = try? Data(contentsOf: dispatchURL), dispatchData.count <= 4_096,
              let dispatch = try? JSONDecoder().decode(Dispatch.self, from: dispatchData),
              dispatch.revision == revision(plan), written >= dispatch.started else { return .none }
        let name = "task-\(step.id).json"
        guard attrs[.type] as? FileAttributeType == .typeRegular else { return .problem("\(name) is not a regular file.", written) }
        guard let size = attrs[.size] as? NSNumber, size.intValue <= 64 * 1024 else { return .problem("\(name) is larger than 64 KB.", written) }
        guard let data = try? Data(contentsOf: url) else { return .problem("\(name) could not be read.", written) }
        let checkpoint: Checkpoint
        do { checkpoint = try JSONDecoder().decode(Checkpoint.self, from: data) }
        catch { return .problem("\(name) is not in the checkpoint format: \(describe(error))", written) }
        guard checkpoint.plan == plan.id, checkpoint.task == step.id else { return .problem("\(name) names another plan or task.", written) }
        guard checkpoint.revision == revision(plan) else { return .problem("\(name) has revision \(checkpoint.revision); the task file says \(revision(plan)).", written) }
        guard checkpoint.run == dispatch.run else { return .problem("\(name) has a run ID from another session; this task's run is \(dispatch.run.uuidString).", written) }
        guard checkpoint.changedFiles.allSatisfy(FeaturePlans.isRelativePath) else { return .problem("\(name) lists a changed file outside the project folder.", written) }
        return .report(Report(checkpoint: redacted(checkpoint), written: written, checkoutPath: folder))
    }

    /// The checkpoint with anything shaped like a token masked. A task about secret handling describes patterns such
    /// as `TOKEN=` or `Bearer` in its summary; rejecting the whole report for that left a finished task looking
    /// unfinished. Masking keeps the value out of the plan, decisions.md, and history, and the task still counts.
    static func redacted(_ checkpoint: Checkpoint) -> Checkpoint {
        let redactor = Redactor()
        var copy = checkpoint
        copy.summary = redactor.redact(copy.summary)
        copy.nextAction = redactor.redact(copy.nextAction)
        copy.checks = copy.checks.map(redactor.redact)
        copy.unverified = copy.unverified.map(redactor.redact)
        copy.blockers = copy.blockers.map(redactor.redact)
        copy.changedFiles = copy.changedFiles.map(redactor.redact)
        copy.checkCommand = copy.checkCommand.map(redactor.redact)
        copy.planChanges = copy.planChanges.map { changes in
            var changes = changes
            changes.add = changes.add?.map { var a = $0; a.title = redactor.redact(a.title); a.detail = a.detail.map(redactor.redact); return a }
            changes.edit = changes.edit?.map { var e = $0; e.title = e.title.map(redactor.redact); e.detail = e.detail.map(redactor.redact); return e }
            return changes
        }
        return copy
    }

    /// A decoding error in words: which field, and what was wrong with it.
    static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return "it is not valid JSON." }
        func field(_ path: [any CodingKey]) -> String {
            let names = path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            return names.isEmpty ? "the file" : "\"" + names.joined(separator: ".").replacingOccurrences(of: ".[", with: "[") + "\""
        }
        switch error {
        case .keyNotFound(let key, let context): return "\"\(key.stringValue)\" is missing\(context.codingPath.isEmpty ? "" : " in " + field(context.codingPath))."
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return "\(field(context.codingPath)) has the wrong type."
        case .dataCorrupted(let context):
            return context.codingPath.isEmpty ? "it is not valid JSON." : "\(field(context.codingPath)) has a value ForgeDeck doesn't accept."
        @unknown default: return "it could not be read."
        }
    }

    /// Why a completed checkpoint, or one that needs the person's check, is not counted as done, or nil when it is.
    public static func notCounted(_ checkpoint: Checkpoint) -> String? {
        guard checkpoint.status == .completed || checkpoint.status == .needsCheck else { return nil }
        if checkpoint.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "it has no summary" }
        if checkpoint.checks.isEmpty { return "it lists no checks" }
        if !checkpoint.blockers.isEmpty { return "it lists \(checkpoint.blockers.count) blocker\(checkpoint.blockers.count == 1 ? "" : "s")" }
        if checkpoint.status == .needsCheck {
            return checkpoint.nextAction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "it doesn't say what you should check" : nil
        }
        if !checkpoint.unverified.isEmpty { return "\(checkpoint.unverified.count) criteri\(checkpoint.unverified.count == 1 ? "on is" : "a are") unverified" }
        return nil
    }

    /// One line, typed into the task's terminal, when its checkpoint can't be used.
    public static func fixMessage(_ plan: FeaturePlan, problem: CheckpointProblem) -> String {
        "\(Brand.name) can't read your checkpoint for task \(problem.task): \(problem.problem.replacingOccurrences(of: "\n", with: " ")) "
            + "Rewrite `\(path(plan))/checkpoints/task-\(problem.task).json` in the format from the task prompt "
            + "(checks, unverified, blockers and changedFiles are lists of strings). Change no code."
    }

    /// Keep an immutable local copy of every observed checkpoint for review and recovery.
    public static func archive(_ reports: [Report], product: Product) throws {
        for checkout in product.checkouts {
            for report in reports where report.checkoutPath == checkout.path {
                guard let plan = product.plans?.first(where: { $0.id == report.checkpoint.plan }) else { continue }
                let relative = path(plan) + "/history/task-" + report.checkpoint.task + "-" + String(report.written.timeIntervalSince1970) + ".json"
                let url = try safeURL(folder: checkout.path, relative: relative)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try write(JSONEncoder().encode(report.checkpoint), folder: checkout.path, relative: relative)
                }
            }
            for plan in product.plans ?? [] {
                let summaries = reports.filter { $0.checkoutPath == checkout.path && $0.checkpoint.plan == plan.id }
                guard !summaries.isEmpty else { continue }
                let text = handoffs(summaries.map(\.checkpoint), plan: plan)
                let relative = path(plan) + "/decisions.md"
                let url = try safeURL(folder: checkout.path, relative: relative)
                if (try? String(contentsOf: url, encoding: .utf8)) != text {
                    try write(Data(text.utf8), folder: checkout.path, relative: relative)
                }
            }
        }
    }

    /// How much of each task's summary decisions.md keeps. Every task reads the file, so it stays short as the plan
    /// grows; the full report stays in the task's checkpoint.
    public static let handoffLimit = 700

    /// decisions.md: a short handoff per task, with where to read the rest.
    public static func handoffs(_ checkpoints: [Checkpoint], plan: FeaturePlan) -> String {
        "# Task handoffs and decisions\n\nAgent-reported context, maintained by ForgeDeck. Each task's full report is in "
            + "`\(path(plan))/checkpoints/`; read one only when this task depends on it.\n\n" + checkpoints.map { c in
                let summary = c.summary.split(whereSeparator: \.isNewline).joined(separator: " ")
                let short = summary.count > handoffLimit
                    ? String(summary.prefix(handoffLimit)).split(separator: " ").dropLast().joined(separator: " ") + " … (full: checkpoints/task-\(c.task).json)"
                    : summary
                return "## Task \(c.task) · \(c.status.rawValue)\n\n\(short)" + (c.nextAction.isEmpty ? "" : "\n\nNext: \(c.nextAction)")
            }.joined(separator: "\n\n")
    }

    /// The most times Continue automatically picks a paused task up again before leaving it to the person.
    public static let maxResumes = 3

    /// The plan's current task when its agent paused it at a clean point (its context ran low) and Continue
    /// automatically is on: ForgeDeck picks it up again in a fresh session, from the checkpoint.
    public static func taskToResume(_ plan: FeaturePlan, reports: [Report]) -> FeaturePlan.Step? {
        guard let step = plan.taskToContinue, (step.resumes ?? 0) < maxResumes,
              let last = reports.last(where: { $0.checkpoint.plan == plan.id && $0.checkpoint.task == step.id }),
              last.checkpoint.status == .paused else { return nil }
        return step
    }

    /// Only explicit completion is translated into the existing progress importer: verified, or finished except for a
    /// check that is the person's, which goes along with it.
    public static func completionReports(_ reports: [Report]) -> [IssueReports.Report] {
        reports.compactMap { report in
            let c = report.checkpoint
            guard c.status == .completed || c.status == .needsCheck, notCounted(c) == nil else { return nil }
            let check = c.status == .needsCheck
                ? FeaturePlan.PersonCheck(action: c.nextAction, command: c.checkCommand, unverified: c.unverified.isEmpty ? nil : c.unverified) : nil
            return IssueReports.Report(entries: [], steps: [.init(plan: c.plan.uuidString, step: c.task, summary: c.summary, check: check,
                                                                  settlesCheck: check == nil)], written: report.written)
        }
    }

    public static func taskPrompt(_ plan: FeaturePlan, step: FeaturePlan.Step, run: UUID, note: String? = nil) -> String {
        let base = path(plan)
        return """
        ForgeDeck assigns ONE approved task: \(step.id) — \(step.title).
        Read `\(base)/tasks/\(taskName(step))`, `\(base)/decisions.md`, and this task's existing checkpoint if present.
        Read earlier task checkpoints only when needed for dependencies. The full brief is `\(base)/brief.md`; it is long, so search it for the sections you need instead of reading it whole.
        Review notes: \(note ?? "None.")
        Follow the task file's Decisions: each is what the person decided, or the prediction they reviewed and left. Don't reopen them; if the code makes one impossible, use status blocked and say why.
        Work only on this task. If its checkpoint exists, an earlier session started it: continue from its nextAction and don't redo what it lists as done. Inspect the actual code before resuming; a previous session may have stopped before reporting.
        Your context window is limited, so keep this session lean: search files and logs for what you need rather than reading them whole, and send long build or test output to a log file, then read only its summary and errors.
        Update the checkpoint (status working) after each milestone, so a fresh session can pick up from it. If the task won't fit in this session (your context was compacted, or most of it is used), stop at a clean point: write status paused with what is done and an exact nextAction, and stop. ForgeDeck resumes the task in a fresh session.
        If the work is finished and committed, every check you could run passes, and all that is left is a check only the person can do (it needs an unlocked screen, a manual play test, or a real device), use status needs_check: put that check in unverified, leave blockers empty, say exactly what to do and what a pass looks like in nextAction, and put the one command that settles it, if there is one, in "checkCommand". ForgeDeck goes on to the next task and keeps the check for the person. Never use needs_check for a check that failed for another reason: fix that first.
        Use status blocked only when you can't finish the work without the person (a decision, an account, or a purchase), and say exactly what they must do in nextAction.
        ForgeDeck owns brief.md, plan.json, decisions.md and tasks/*.md. Do not edit them. To change the plan, put "planChanges" in your checkpoint: \
        {"add": [{"title": "What the new task does", "detail": "Scope and acceptance criteria", "after": "<task id>"}], "edit": [{"task": "<this or a later task id>", "title": "...", "detail": "..."}]}. \
        Add a task for necessary work you found outside this task's scope instead of doing it now, and edit this task or a later one when what it must do changed. \
        Only this task and later tasks that haven't finished can change, never one the person wrote or edited; at most \(PlanChanges.maxAddsPerTask) new tasks per task. \
        ForgeDeck names new tasks after this one (\(step.id)a, \(step.id)b) and applies each change once, so keep planChanges as they are when you update the checkpoint. \
        Don't put a task's id in its title.
        Write `\(base)/checkpoints/task-\(step.id).json` atomically when starting, when blocked, and before stopping:
        {"plan":"\(plan.id.uuidString)","revision":"\(revision(plan))","task":"\(step.id)","run":"\(run.uuidString)","status":"working","summary":"What changed and decisions made","changedFiles":["relative/path"],"checks":["command: result"],"unverified":[],"blockers":[],"nextAction":"Next concrete action"}
        changedFiles, checks, unverified and blockers are lists of plain strings.
        Status is working, blocked, paused, needs_check, or completed. Include repository-relative changedFiles and checks with commands and results. Record unmet acceptance criteria in unverified. completed requires all criteria satisfied, nonempty checks, and empty blockers and unverified. ForgeDeck imports this report automatically; completion remains agent-reported evidence. Never claim a check you did not run.
        Preserve useful earlier decisions and verification in the checkpoint when updating it. Do not use issues-done.json for this task. Stop after this task; ForgeDeck dispatches the next one. Do not push, deploy, or change GitHub issues.
        """
    }
}
