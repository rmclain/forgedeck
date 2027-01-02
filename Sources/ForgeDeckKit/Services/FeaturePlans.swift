import Foundation

// Plans in the Issues tab. Plan with the agent starts it with the feature and a plan ID; the agent reads the code,
// may ask questions, and writes `.forgedeck/plan.json` without changing anything else. The app checks the file as
// untrusted input and copies it into the product's record, where the person ticks the steps to do, adds notes, and
// executes, revises, or discards it. Progress comes back through `.forgedeck/issues-done.json`.

public struct FeaturePlan: Codable, Identifiable, Hashable, Sendable {
    public enum Phase: String, Codable, Sendable { case planning, ready, executing, done }

    /// A decision a step will make while it runs on its own, with what the agent predicts it will do. The person
    /// answers before approving, or leaves the prediction to stand. The task gets the outcome either way.
    public struct Question: Codable, Hashable, Sendable {
        public var question: String
        /// The answer the agent goes with unless the person changes it.
        public var prediction: String
        /// Other answers the agent sees, for one-click picks. May be empty.
        public var choices: [String]?
        /// The person's answer. nil: the prediction stands.
        public var answer: String?

        public init(question: String, prediction: String, choices: [String]? = nil, answer: String? = nil) {
            self.question = question
            self.prediction = prediction
            self.choices = choices
            self.answer = answer
        }

        /// What the task follows: the person's answer, or the prediction.
        public var outcome: String { answer ?? prediction }
        public var isAnswered: Bool { answer != nil }
        /// The prediction first, then the other choices, without repeats.
        public var options: [String] {
            var seen = Set<String>()
            return ([prediction] + (choices ?? [])).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
    }

    /// A check only the person can do on a task whose work is finished: an unlocked screen, a play test, a real device.
    /// The plan goes on to the next task and finishes once every one of these is settled.
    public struct PersonCheck: Codable, Hashable, Sendable {
        /// Exactly what to do.
        public var action: String
        /// The one command that settles it, when there is one. Tasks with the same command are settled together.
        public var command: String?
        public var unverified: [String]?

        public init(action: String, command: String? = nil, unverified: [String]? = nil) {
            self.action = action
            self.command = command
            self.unverified = unverified
        }

        /// The command without differences in spacing, or nil when there is none.
        var commandKey: String? {
            let words = (command ?? "").split(whereSeparator: \.isWhitespace)
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
    }

    public struct Step: Codable, Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var detail: String?
        public var files: [String]?
        public var optional: Bool?
        /// The person's choices before executing.
        public var skipped: Bool?
        public var note: String?
        /// Reported by the agent while executing.
        public var doneAt: Date?
        public var summary: String?
        /// How many times ForgeDeck picked the task up again in a fresh session after its agent paused it.
        public var resumes: Int?
        /// Added by the person while reviewing or running the plan, not proposed by the agent.
        public var added: Bool?
        /// Decisions this step will make on its own, each with the agent's prediction and the person's answer.
        public var questions: [Question]?
        /// The agent the task's current run started with, by program name. nil: the product's agent.
        public var agent: String?
        /// The model the task's current run started with, when one was picked for it. nil: the agent's model for the product.
        public var model: String?
        /// How many times the overseer moved this task to another agent.
        public var switches: Int?
        /// The overseer's notes on this task: handoffs, answers, waits. Newest last.
        public var overseerNotes: [String]?
        /// When the task starts again with the same agent, after its usage resets.
        public var waitUntil: Date?
        /// The check command and the review for the task's last completed run.
        public var gate: TaskGate?
        /// Set on a step the reviewer added: the task whose review found what it fixes.
        public var reviewOf: String?
        /// Set on a step a running task's agent added to the plan through its checkpoint: that task's id.
        public var addedByTask: String?
        /// Set when a running task's agent changed this step through its checkpoint: that task's id.
        public var editedByTask: String?
        /// The person changed this step's title or detail. A running task's agent leaves it as they wrote it.
        public var editedByPerson: Bool?
        /// Set while the finished task waits for a check only the person can do. nil: nothing is waiting.
        public var personCheck: PersonCheck?
        /// Set on a step added because the person's check of a task failed: that task's id.
        public var checkOf: String?

        public init(id: String, title: String, detail: String? = nil, files: [String]? = nil, optional: Bool? = nil) {
            self.id = id
            self.title = title
            self.detail = detail
            self.files = files
            self.optional = optional
        }

        public var isSkipped: Bool { skipped == true }
        /// The task's work is finished. It may still wait for the person's check: see `needsCheck`.
        public var isDone: Bool { doneAt != nil }
        public var needsCheck: Bool { isDone && personCheck != nil }

        /// The decisions as lines for a task file or a prompt, or nil when the step has none.
        public var decisionLines: String? {
            guard let questions, !questions.isEmpty else { return nil }
            return questions.map { q in
                q.isAnswered ? "- \(q.question) — The person decided: \(q.outcome)" : "- \(q.question) — Go with the prediction (the person saw it and left it): \(q.outcome)"
            }.joined(separator: "\n")
        }
    }

    public var id = UUID()
    /// What the person asked for: a typed feature or an issue's title and notes.
    public var request: String
    public var issueID: UUID?
    /// Set when one plan covers several items from the Issues list. Optional, so plans saved before it load unchanged.
    public var issueIDs: [UUID]?
    public var phase: Phase = .planning
    public var createdAt = Date.now
    /// When the agent was last asked for a plan (first time or a revision). Only a file written after it counts.
    public var requestedAt = Date.now
    public var startedWith: String?
    public var title: String?
    public var summary: String?
    public var steps: [Step] = []
    public var questions: [String]?
    public var risks: [String]?
    public var revisions: Int?
    public var executedAt: Date?
    public var doneAt: Date?
    /// Start the next task on its own when the current one reports completed. Optional, so older plans load unchanged.
    public var autoContinue: Bool?
    /// Approve the plan as it is and start its first task as soon as the agent finishes writing it, with
    /// `autoContinue` deciding whether later tasks start on their own. Set from a prompt on the paired Mac.
    public var startWhenReady: Bool?
    /// A new project's plan held back while the person picks skills, so the planning session starts with them.
    public var waitingForSkills: Bool?
    /// What happens when a task's agent runs out of usage. nil: the overseer's setting.
    public var onLimit: String?
    /// Have another agent review each task. nil: the overseer's setting.
    public var review: Bool?
    /// The experience critic's look at the plan before it is approved. Optional, so older plans load unchanged.
    public var critique: PlanCritique?
    /// The audit this plan came from (a PlanReviewFocus raw value), or nil for a plan from a brief or an issue.
    public var audit: String?
    /// Keys of the plan changes running tasks asked for that were already applied, so each is applied once.
    public var appliedAgentChanges: [String]?

    public init(id: UUID = UUID(), request: String, issueID: UUID? = nil, createdAt: Date = .now) {
        self.id = id
        self.request = request
        self.issueID = issueID
        self.createdAt = createdAt
        self.requestedAt = createdAt
    }

    /// Every item from the Issues list this plan is for: the several it was made from, or the one.
    public var linkedIssueIDs: [UUID] { issueIDs ?? issueID.map { [$0] } ?? [] }

    /// The agent's title once it wrote one, otherwise the first line of the request.
    public var name: String {
        if let title, !title.isEmpty { return title }
        // The first line with words, without Markdown heading or quote marks: a pasted prompt often starts "# Title".
        let first = request.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*> \t")) }
            .first { !$0.isEmpty } ?? request
        return first.count > 80 ? String(first.prefix(79)) + "…" : first
    }

    public var chosenSteps: [Step] { steps.filter { !$0.isSkipped } }

    /// The task to start on its own after a task finished: only while executing with Continue automatically on.
    /// A blocked, paused, unreadable, or not-counted checkpoint never finishes a task, so the plan stops there.
    public var taskToContinue: Step? {
        guard autoContinue == true, phase == .executing else { return nil }
        return chosenSteps.first { !$0.isDone }
    }
    public var progress: (done: Int, total: Int) { (chosenSteps.filter(\.isDone).count, chosenSteps.count) }

    /// Every chosen task's work is finished, so no agent has anything left to do. Checks may still wait for the person.
    public var isBuilt: Bool { !chosenSteps.isEmpty && chosenSteps.allSatisfy(\.isDone) }
    /// Built, and no check waits for the person.
    public var isComplete: Bool { isBuilt && !chosenSteps.contains(where: \.needsCheck) }

    /// The checks waiting for the person. Tasks settled by the same command share one, with the newest task's wording.
    public var checkGroups: [(steps: [Step], check: PersonCheck)] {
        var groups: [(steps: [Step], check: PersonCheck)] = []
        for step in chosenSteps where step.needsCheck {
            guard let check = step.personCheck else { continue }
            if let key = check.commandKey, let index = groups.firstIndex(where: { $0.check.commandKey == key }) {
                groups[index].steps.append(step)
                groups[index].check = check
            } else {
                groups.append(([step], check))
            }
        }
        return groups
    }

    /// When the plan finished, for its place in the history. Older plans without a date use when they were made.
    public var finishedAt: Date { doneAt ?? createdAt }
}

/// Finished plans, kept until the person deletes one: nothing prunes them by age or count.
public enum PlanHistory {
    /// A product's finished plans, newest first.
    public static func done(_ plans: [FeaturePlan]) -> [FeaturePlan] {
        plans.filter { $0.phase == .done }.sorted { $0.finishedAt > $1.finishedAt }
    }

    /// Every finished plan across these products, newest first, with its product. Demo products only when asked;
    /// their rows carry the demo badge.
    public static func entries(_ products: [Product], includingDemo: Bool = false) -> [(product: Product, plan: FeaturePlan)] {
        products.filter { includingDemo || !$0.isDemo }
            .flatMap { product in done(product.plans ?? []).map { (product: product, plan: $0) } }
            .sorted { $0.plan.finishedAt > $1.plan.finishedAt }
    }

    /// The agents that ran the plan's tasks, by name, in the order they first appear.
    public static func agents(_ plan: FeaturePlan, default program: String) -> [String] {
        var seen: [String] = []
        for step in plan.chosenSteps where step.isDone {
            let name = AgentCatalog.name(step.agent ?? program)
            if !seen.contains(name) { seen.append(name) }
        }
        return seen
    }
}

/// What `.forgedeck/plan.json` held, checked.
public struct PlanFile: Hashable, Sendable {
    public var planID: UUID?
    public var title: String?
    public var summary: String?
    public var steps: [FeaturePlan.Step]
    public var questions: [String]
    public var risks: [String]
    public var written: Date
    public var problems: [String]
    public var isUsable: Bool { problems.isEmpty && planID != nil && !steps.isEmpty }
}

public enum FeaturePlans {
    public static let relativePath = ".forgedeck/plan.json"
    static let maxBytes = 64 * 1024
    public static let maxSteps = 30
    // Guidance the agent is given. Longer text is kept, not refused: the 64 KB file cap bounds it, and a plan that
    // runs a little long is still a plan. Only a title is cut, because rows and menus show it on one line.
    static let maxTitle = 200
    static let maxDetail = 1_500
    static let maxSummary = 2_000
    static let maxFiles = 20
    static let maxNotes = 10
    public static let maxStepQuestions = 3

    // Planning-phase rules, adapted from obra/superpowers (writing-plans, test-driven-development,
    // verification-before-completion, systematic-debugging). Only planning prompts carry them; task sessions don't.

    /// How the planner reads: only what the plan needs.
    public static let planningReadRule = "Read only what the plan needs: search for the right files first, then read the parts that matter, not whole folders. "
        + "For a wide search, use a subagent and keep only its conclusion. "
        + "For a bug, find its root cause before planning the fix: a fix for the symptom is not a plan."
    /// How each step is cut and what its detail holds, so its session can start without searching or guessing.
    public static let planningStepRule = "Map the files first: which ones change or are new, and what each is for; follow the code's existing patterns. "
        + "Fold setup, config, and docs into the step that needs them; split only where a reviewer could reject one step and accept its neighbor. "
        + "Each step's session sees only its own step, so its detail names: the exact files and the functions, types, or patterns to reuse; "
        + "what it uses from earlier steps and what later steps rely on (exact names and signatures, the same in every step); "
        + "the test to write first and what it asserts, with exact values from the brief; and the command that proves it done, with the result that means it passed. "
        + "Write decisions, not code bodies. No lines that decide nothing (\u{201C}handle edge cases\u{201D}, \u{201C}add tests\u{201D}, TBD). "
        + "Say shared constraints once, in summary, with exact values, not in every step."
    /// The planner's own check before it hands the plan over.
    public static let planningSelfReview = "Before you hand it over, check it yourself: every requirement in the brief has a step; names and signatures match across steps; "
        + "no step is vague or holds the code itself; and put in risks the inputs or failures most likely to bite a user that no step's tests cover yet, "
        + "adding each one's test to the step that owns the code."
    static let maxChoices = 4
    static let maxQuestion = 300
    static let maxAnswer = 300

    // MARK: Reading

    public static func read(_ product: Product) -> [PlanFile] {
        product.checkouts.flatMap { checkout in
            [read(folder: checkout.path)].compactMap { $0 } + (product.plans ?? []).compactMap { plan in
                read(folder: checkout.path, relative: PlanWorkspace.path(plan) + "/proposal.json")
            }
        }
    }

    public static func read(folder: String, relative: String = relativePath) -> PlanFile? {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: relative) else { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let written = attributes[.modificationDate] as? Date ?? .distantPast
        let empty = { (problem: String) in
            PlanFile(planID: nil, steps: [], questions: [], risks: [], written: written, problems: [problem])
        }
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else { return empty("\(relativePath) is not a regular file.") }
        guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maxBytes else { return empty("\(relativePath) is larger than 64 KB.") }
        guard let data = try? Data(contentsOf: url) else { return empty("\(relativePath) could not be read.") }
        return parse(data, written: written)
    }

    public static func parse(_ data: Data, written: Date) -> PlanFile {
        struct File: Decodable {
            struct Question: Decodable { var question: String?; var prediction: String?; var choices: [String]? }
            struct Step: Decodable { var id: String?; var title: String?; var detail: String?; var files: [String]?; var optional: Bool?; var questions: [Question]? }
            var plan: String?
            var title: String?
            var summary: String?
            var steps: [Step]?
            var questions: [String]?
            var risks: [String]?
        }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            return PlanFile(planID: nil, steps: [], questions: [], risks: [], written: written,
                            problems: ["\(relativePath) is not valid JSON in the plan format."])
        }
        var problems: [String] = []
        let planID = file.plan.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
        if planID == nil { problems.append("It has no plan ID, or the ID is not the one \(Brand.name) sent.") }
        let raw = file.steps ?? []
        if raw.isEmpty { problems.append("It has no steps.") }
        if raw.count > maxSteps { problems.append("It has \(raw.count) steps; the most is \(maxSteps).") }
        var seen = Set<String>()
        var steps: [FeaturePlan.Step] = []
        for (index, step) in raw.prefix(maxSteps).enumerated() {
            let label = "Step \(index + 1)"
            let id = (step.id ?? "").trimmingCharacters(in: .whitespaces)
            let title = StepTitles.withoutID((step.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines), id: id)
            if id.isEmpty || id.count > 20 || !id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) {
                problems.append("\(label) needs a short id made of letters, numbers, dots, dashes, or underscores.")
            } else if !seen.insert(id).inserted {
                problems.append("\(label) repeats the id \(id).")
            }
            if title.isEmpty { problems.append("\(label) has no title.") }
            let files = (step.files ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if files.count > maxFiles { problems.append("\(label) lists more than \(maxFiles) files.") }
            if files.contains(where: { !isRelativePath($0) }) { problems.append("\(label) lists a file outside the project folder.") }
            if [title, step.detail ?? ""].contains(where: Redactor.looksLikeSecret) || files.contains(where: Redactor.looksLikeSecret) {
                problems.append("\(label) holds text that looks like a secret.")
            }
            let detail = step.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
            var made = FeaturePlan.Step(id: id, title: String(title.prefix(maxTitle)), detail: detail?.isEmpty == false ? detail : nil,
                                        files: files.isEmpty ? nil : Array(files.prefix(maxFiles)), optional: step.optional == true ? true : nil)
            let questions = (step.questions ?? []).compactMap { raw -> FeaturePlan.Question? in
                let question = (raw.question ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !question.isEmpty else { return nil }
                let prediction = (raw.prediction ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let choices = (raw.choices ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    .prefix(maxChoices).map { String($0.prefix(maxAnswer)) }
                return FeaturePlan.Question(question: String(question.prefix(maxQuestion)), prediction: String(prediction.prefix(maxAnswer)),
                                            choices: choices.isEmpty ? nil : Array(choices))
            }
            if questions.count > maxStepQuestions { problems.append("\(label) asks more than \(maxStepQuestions) questions.") }
            if questions.contains(where: { $0.prediction.isEmpty }) { problems.append("\(label) has a question without a prediction: say what you'd do if no one answers.") }
            if questions.contains(where: { q in ([q.question, q.prediction] + (q.choices ?? [])).contains(where: Redactor.looksLikeSecret) }) {
                problems.append("\(label) has a question that holds text that looks like a secret.")
            }
            if !questions.isEmpty { made.questions = Array(questions.prefix(maxStepQuestions)) }
            steps.append(made)
        }
        let clean = { (list: [String]?, name: String) -> [String] in
            let items = (list ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if items.count > maxNotes { problems.append("It lists more than \(maxNotes) \(name).") }
            if items.contains(where: Redactor.looksLikeSecret) { problems.append("Its \(name) hold text that looks like a secret.") }
            return items.prefix(maxNotes).map { String($0.prefix(500)) }
        }
        let questions = clean(file.questions, "questions")
        let risks = clean(file.risks, "risks")
        let summary = file.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let summary, Redactor.looksLikeSecret(summary) || Redactor.looksLikeSecret(file.title ?? "") {
            problems.append("The title or summary holds text that looks like a secret.")
        }
        let title = file.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlanFile(planID: planID, title: title?.isEmpty == false ? String(title!.prefix(maxTitle)) : nil,
                        summary: summary?.isEmpty == false ? summary : nil,
                        steps: steps, questions: questions, risks: risks, written: written, problems: problems)
    }

    static func isRelativePath(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.hasPrefix("~") && !path.split(separator: "/").contains("..") && !path.contains("://")
    }

    // MARK: Applying

    /// A plan waiting for the agent takes the first usable file with its ID written after it was asked for.
    /// Returns the plans and the ones that became ready.
    public static func applyFiles(_ files: [PlanFile], to plans: [FeaturePlan]) -> (plans: [FeaturePlan], ready: [FeaturePlan]) {
        var plans = plans
        var ready: [FeaturePlan] = []
        for file in files where file.isUsable {
            guard let index = plans.firstIndex(where: { $0.id == file.planID && $0.phase == .planning }),
                  file.written >= plans[index].requestedAt else { continue }
            plans[index].title = file.title
            plans[index].summary = file.summary
            plans[index].steps = carryAnswers(from: plans[index].steps, to: file.steps)
            plans[index].questions = file.questions.isEmpty ? nil : file.questions
            plans[index].risks = file.risks.isEmpty ? nil : file.risks
            plans[index].phase = .ready
            ready.append(plans[index])
        }
        return (plans, ready)
    }

    /// The plans that just became ready and were asked to start on their own. A plan held for skills, or with no
    /// task left after the person's choices, waits for review instead.
    public static func toStartOnReady(_ ready: [FeaturePlan]) -> [FeaturePlan] {
        ready.filter { $0.startWhenReady == true && $0.phase == .ready && $0.waitingForSkills != true && !$0.chosenSteps.isEmpty }
    }

    /// A revised plan that asks a question the person already answered keeps their answer.
    static func carryAnswers(from old: [FeaturePlan.Step], to new: [FeaturePlan.Step]) -> [FeaturePlan.Step] {
        var answers: [String: String] = [:]
        for question in old.flatMap({ $0.questions ?? [] }) {
            if let answer = question.answer { answers[question.question.lowercased()] = answer }
        }
        guard !answers.isEmpty else { return new }
        return new.map { step in
            var step = step
            step.questions = step.questions?.map { question in
                var question = question
                if let answer = answers[question.question.lowercased()], answer.caseInsensitiveCompare(question.prediction) != .orderedSame { question.answer = answer }
                return question
            }
            return step
        }
    }

    /// The problems with a file meant for a plan that is still waiting, so the row can say why nothing showed up.
    public static func problems(_ files: [PlanFile], for plan: FeaturePlan) -> [String] {
        guard plan.phase == .planning else { return [] }
        return files.first { $0.written >= plan.requestedAt && ($0.planID == plan.id || $0.planID == nil) && !$0.isUsable }?.problems ?? []
    }

    /// Marks steps the agent reported done. A plan whose chosen steps are all done moves to done, once no check waits
    /// for the person.
    /// A ready plan counts too: the person often tells the agent to go ahead in its terminal instead of pressing
    /// Execute. Its first reported step (written after the plan was asked for) moves it to executing.
    public static func applyProgress(_ reports: [IssueReports.Report], to plans: [FeaturePlan], now: Date = .now)
        -> (plans: [FeaturePlan], stepsDone: Int, finished: [FeaturePlan]) {
        var plans = plans
        var count = 0
        var finished: [FeaturePlan] = []
        let redactor = Redactor()
        func finish(_ p: Int) {
            guard plans[p].isComplete else { return }
            plans[p].phase = .done
            plans[p].doneAt = now
            finished.append(plans[p])
        }
        for report in reports {
            for entry in report.steps {
                guard let planID = UUID(uuidString: entry.plan.trimmingCharacters(in: .whitespaces)),
                      let p = plans.firstIndex(where: { $0.id == planID && ($0.phase == .executing || $0.phase == .ready) }),
                      report.written >= (plans[p].executedAt ?? plans[p].requestedAt),
                      let s = plans[p].steps.firstIndex(where: { $0.id == entry.step.trimmingCharacters(in: .whitespaces) }),
                      !plans[p].steps[s].isSkipped else { continue }
                if plans[p].steps[s].needsCheck, entry.settlesCheck {
                    // One passing run settles every task that waits on the same command.
                    let key = plans[p].steps[s].personCheck?.commandKey
                    for i in plans[p].steps.indices where i == s || (key != nil && plans[p].steps[i].personCheck?.commandKey == key) {
                        plans[p].steps[i].personCheck = nil
                        count += 1
                    }
                    finish(p)
                    continue
                }
                guard !plans[p].steps[s].isDone else { continue }
                if plans[p].phase == .ready {
                    plans[p].phase = .executing
                    plans[p].executedAt = plans[p].executedAt ?? now
                }
                let summary = redactor.redact(entry.summary ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                plans[p].steps[s].doneAt = now
                plans[p].steps[s].summary = summary.isEmpty ? nil : String(summary.prefix(IssueReports.maxSummary))
                plans[p].steps[s].personCheck = entry.check
                count += 1
                finish(p)
            }
        }
        return (plans, count, finished)
    }

    /// The person's check of a finished task failed: a step right after it fixes what they saw, so it runs before any
    /// later task. The fix reports its own check, so the failed one stops waiting. nil when the task waits for no check.
    public static func failCheck(_ id: String, note: String, in plan: FeaturePlan) -> (plan: FeaturePlan, fix: FeaturePlan.Step)? {
        guard plan.phase == .executing, let index = plan.steps.firstIndex(where: { $0.id == id }), plan.steps[index].needsCheck,
              let check = plan.steps[index].personCheck else { return nil }
        let task = plan.steps[index]
        let taken = Set(plan.steps.map(\.id))
        let base = String(id.prefix(16))
        var fixID = base + "f"
        var n = 2
        while taken.contains(fixID) { fixID = base + "f\(n)"; n += 1 }
        let seen = Redactor().redact(note).trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = "The person checked task \(id) (\(task.title)) and it failed.\n"
            + "What they did: \(check.action.prefix(500))\n"
            + "What they saw: \(seen.isEmpty ? "They gave no details. Read the newest output or log of that check first." : String(seen.prefix(500)))\n\n"
            + "Acceptance: the cause is found and fixed, and the same check passes. If only the person can run it, report needs_check again."
        var fix = FeaturePlan.Step(id: fixID, title: "Fix what your check of task \(id) found", detail: String(detail.prefix(maxDetail)), files: task.files)
        fix.checkOf = id
        var plan = plan
        plan.steps[index].personCheck = nil
        plan.steps.insert(fix, at: index + 1)
        return (plan, fix)
    }

    /// The issues made from the steps the person left out, so they aren't lost.
    public static func issuesForSkippedSteps(_ plan: FeaturePlan, now: Date = .now) -> [ProductIssue] {
        plan.steps.filter(\.isSkipped).map { step in
            let notes = [step.detail, "Left out of the plan \u{201C}\(plan.name)\u{201D}."].compactMap { $0 }.joined(separator: "\n\n")
            return ProductIssue(title: String(step.title.prefix(ProductIssues.maxTitle)), notes: String(notes.prefix(ProductIssues.maxNotes)), createdAt: now)
        }
    }

    // MARK: The person's edits

    /// The key the review sheet keeps an answer under: step id and question number.
    public static func answerKey(step: String, index: Int) -> String { "\(step)#\(index)" }

    /// An answer given on the command line, "2.1=WCAG AAA": step 2, its first question. Returns the answer key and the
    /// answer, or nil when the text is not in that form.
    public static func answerArgument(_ text: String) -> (key: String, answer: String)? {
        guard let equals = text.firstIndex(of: "=") else { return nil }
        let ref = text[..<equals].trimmingCharacters(in: .whitespaces)
        let answer = text[text.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dot = ref.lastIndex(of: "."), let number = Int(ref[ref.index(after: dot)...]), number >= 1,
              !answer.isEmpty else { return nil }
        let step = String(ref[..<dot])
        guard !step.isEmpty else { return nil }
        return (answerKey(step: step, index: number - 1), answer)
    }

    /// Answer keys that name no question in the plan, as "step.number" for the person.
    public static func unknownAnswers(_ answers: [String: String], in plan: FeaturePlan) -> [String] {
        var known = Set<String>()
        for step in plan.steps {
            for index in (step.questions ?? []).indices { known.insert(answerKey(step: step.id, index: index)) }
        }
        return answers.keys.filter { !known.contains($0) }.sorted().map { key in
            guard let hash = key.lastIndex(of: "#"), let index = Int(key[key.index(after: hash)...]) else { return key }
            return "\(key[..<hash]).\(index + 1)"
        }
    }

    /// Stores the person's answers on the steps' questions. An empty answer, or one that repeats the prediction,
    /// leaves the prediction to stand.
    public static func applyAnswers(_ answers: [String: String], to plan: FeaturePlan) -> FeaturePlan {
        var plan = plan
        for s in plan.steps.indices {
            guard var questions = plan.steps[s].questions else { continue }
            for q in questions.indices {
                let text = (answers[answerKey(step: plan.steps[s].id, index: q)] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let same = text.caseInsensitiveCompare(questions[q].prediction) == .orderedSame
                questions[q].answer = text.isEmpty || same || Redactor.looksLikeSecret(text) ? nil : String(text.prefix(maxAnswer))
            }
            plan.steps[s].questions = questions
        }
        return plan
    }

    /// How many questions the plan asks, and how many the person answered differently from the prediction.
    public static func questionCount(_ plan: FeaturePlan) -> (asked: Int, answered: Int) {
        let all = plan.steps.flatMap { $0.questions ?? [] }
        return (all.count, all.filter(\.isAnswered).count)
    }

    /// Adds a step the person wrote, after `after` or at the end, or says why it can't be added.
    /// Adds a step: at the end, right after or before a step, or at a 1-based position (clamped to the plan).
    /// Naming a step that is not in the plan is an error, never a silent append at the end.
    public static func addStep(to plan: FeaturePlan, title: String, detail: String = "", after: String? = nil,
                               before: String? = nil, position: Int? = nil, id wanted: String? = nil)
        -> Result<FeaturePlan, EditProblem> {
        let title = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard plan.phase != .planning else { return .failure(.notEditable) }
        guard !title.isEmpty else { return .failure(.noTitle) }
        guard plan.steps.count < maxSteps else { return .failure(.tooMany) }
        guard !Redactor.looksLikeSecret(title), !Redactor.looksLikeSecret(detail) else { return .failure(.secret) }
        var id = wanted ?? String((plan.steps.compactMap { Int($0.id) }.max() ?? 0) + 1)
        while plan.steps.contains(where: { $0.id == id }) { id += "a" }
        var step = FeaturePlan.Step(id: id, title: String(title.prefix(maxTitle)), detail: detail.isEmpty ? nil : String(detail.prefix(maxDetail)))
        step.added = true
        var plan = plan
        let index: Int
        if let after {
            guard let found = plan.steps.firstIndex(where: { $0.id == after }) else { return .failure(.missing) }
            index = found + 1
        } else if let before {
            guard let found = plan.steps.firstIndex(where: { $0.id == before }) else { return .failure(.missing) }
            index = found
        } else if let position {
            index = min(max(position, 1), plan.steps.count + 1) - 1
        } else {
            index = plan.steps.endIndex
        }
        plan.steps.insert(step, at: index)
        // A step added to a finished plan opens it again: the new step is work still to do.
        if plan.phase == .done { plan.phase = .executing; plan.doneAt = nil }
        return .success(plan)
    }

    /// Removes a step that isn't done, or says why not. A running plan whose remaining steps are all done is then finished.
    public static func removeStep(_ id: String, from plan: FeaturePlan, now: Date = .now) -> Result<FeaturePlan, EditProblem> {
        guard plan.phase == .ready || plan.phase == .executing else { return .failure(.notEditable) }
        guard let index = plan.steps.firstIndex(where: { $0.id == id }) else { return .failure(.missing) }
        guard !plan.steps[index].isDone else { return .failure(.done) }
        guard plan.steps.count > 1 else { return .failure(.last) }
        var plan = plan
        plan.steps.remove(at: index)
        if plan.phase == .executing, plan.isComplete {
            plan.phase = .done
            plan.doneAt = now
        }
        return .success(plan)
    }

    /// Replaces a step's title and detail; nil leaves that part as it is. A finished step stays as it was done.
    public static func editStep(_ id: String, title: String?, detail: String?, in plan: FeaturePlan) -> Result<FeaturePlan, EditProblem> {
        guard plan.phase == .ready || plan.phase == .executing else { return .failure(.notEditable) }
        guard let index = plan.steps.firstIndex(where: { $0.id == id }) else { return .failure(.missing) }
        guard !plan.steps[index].isDone else { return .failure(.done) }
        let title = title?.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, title.isEmpty { return .failure(.noTitle) }
        guard !Redactor.looksLikeSecret(title ?? ""), !Redactor.looksLikeSecret(detail ?? "") else { return .failure(.secret) }
        var plan = plan
        if let title { plan.steps[index].title = String(title.prefix(maxTitle)) }
        if let detail { plan.steps[index].detail = detail.isEmpty ? nil : String(detail.prefix(maxDetail)) }
        return .success(plan)
    }

    /// Moves a step up (-1) or down (+1). Nil when it's already at that end.
    /// Moves a step to a 1-based position (clamped to the plan).
    public static func moveStep(_ id: String, to position: Int, in plan: FeaturePlan) -> FeaturePlan? {
        guard plan.phase == .ready || plan.phase == .executing,
              let index = plan.steps.firstIndex(where: { $0.id == id }) else { return nil }
        var plan = plan
        let step = plan.steps.remove(at: index)
        plan.steps.insert(step, at: min(max(position, 1), plan.steps.count + 1) - 1)
        return plan
    }

    public static func moveStep(_ id: String, by offset: Int, in plan: FeaturePlan) -> FeaturePlan? {
        guard plan.phase == .ready || plan.phase == .executing,
              let index = plan.steps.firstIndex(where: { $0.id == id }), plan.steps.indices.contains(index + offset) else { return nil }
        var plan = plan
        plan.steps.swapAt(index, index + offset)
        return plan
    }

    public enum EditProblem: Error, Equatable {
        case notEditable, noTitle, tooMany, secret, done, last, missing
        public var message: String {
            switch self {
            case .notEditable: "The plan is still being written. Edit it once it is ready."
            case .noTitle: "Give the step a title."
            case .tooMany: "A plan has at most \(FeaturePlans.maxSteps) steps."
            case .secret: "The step holds text that looks like a secret. Keep secrets in the Secrets tab."
            case .done: "A finished step stays in the plan."
            case .last: "A plan needs at least one step. Delete the plan instead."
            case .missing: "That step is no longer in the plan."
            }
        }
    }

    // MARK: Messages to the agent

    /// The agent's first message: plan only, change nothing.
    public static func planPrompt(_ plan: FeaturePlan, issue: ProductIssue?, product: Product) -> String {
        planPrompt(plan, issues: issue.map { [$0] } ?? [], product: product)
    }

    /// The request for several items at once: one plan that covers them all.
    public static func request(for issues: [ProductIssue]) -> String {
        "\(issues.count) items from the Issues list, as one plan: " + issues.map(\.title).joined(separator: "; ")
    }

    public static func planPrompt(_ plan: FeaturePlan, issues: [ProductIssue], product: Product) -> String {
        let relativePath = PlanWorkspace.path(plan) + "/proposal.json"
        let redactor = Redactor()
        var lines: [String]
        if issues.count > 1 {
            let limit = ProductIssues.notesLimit(count: issues.count)
            lines = ["\(Brand.name) asks for one plan for \(product.name) that covers these \(issues.count) items from its Issues list, before anything is built:"]
            for (index, issue) in issues.enumerated() { lines += ["", "\(index + 1). " + ProductIssues.describe(issue, product: product, notesLimit: limit)] }
            lines += ["", "Group related items into shared steps where that makes sense, and name the items each step covers in its detail."]
        } else {
            lines = ["\(Brand.name) asks for a plan for \(product.name), before anything is built:",
                     "Read the complete feature brief at `\(PlanWorkspace.path(plan))/brief.md`. Preserve all its requirements; do not silently drop scope."]
        }
        if issues.count == 1, let issue = issues.first {
            let notes = redactor.redact(issue.notes).trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty, !plan.request.contains(notes) { lines += ["Notes: " + notes] }
            if let number = issue.githubNumber, let repo = ProductIssues.githubRepository(issue, product: product) {
                lines += ["It is GitHub issue #\(number). Read it with `gh issue view \(number) --repo \(repo) --comments` if it helps."]
            }
        }
        lines += ["Plan ID: \(plan.id.uuidString)",
                  "",
                  "1. Read the code this touches, and recent commits if they help. " + planningReadRule,
                  "2. If something important is unclear about the whole feature, ask up to four short numbered questions in one message and wait for the answers. "
                      + "Skip what the code already answers. Questions about a single step go in that step instead (see questions below).",
                  "3. Write `\(relativePath)` in this folder:",
                  "   {\"plan\": \"\(plan.id.uuidString)\", \"title\": \"Short name for the feature\", \"summary\": \"Two or three sentences: the approach.\",",
                  "    \"steps\": [{\"id\": \"1\", \"title\": \"What this step does\", \"detail\": \"What changes and how you'll check it\", "
                      + "\"files\": [\"src/example.ts\"], \"optional\": false, "
                      + "\"questions\": [{\"question\": \"A decision this step makes\", \"prediction\": \"What you will do if no one answers\", \"choices\": [\"Another reasonable answer\"]}]}],",
                  "    \"questions\": [\"Anything still open\"], \"risks\": [\"What could break\"]}",
                  "   Steps go in the order you would do them, usually 3 to 12. Each step is one agent session: one context window, so keep it to one area of the code "
                      + "and a handful of files, finished and tested on its own. Split anything bigger into more steps. Include explicit acceptance criteria and dependencies in each detail. Put essential cross-task constraints in summary. "
                      + "Ids are \"1\", \"2\", and so on. Files are paths relative to this folder. Mark a step optional when the feature works without it. " + planningStepRule,
                  "   Each step runs later in its own session with no one watching, so predict for each step the decisions it will have to make on its own: "
                      + "choices the person would likely want a say in (what the user sees, naming, data shape, a library or service, scope, a trade-off). "
                      + "Give each step 0 to \(maxStepQuestions) questions, each with your prediction: the answer you'd go with, picked from the brief and the code. "
                      + "Keep the prediction and choices to a few words each. Add up to \(maxChoices) other choices when there are real alternatives. Ask only what changes what gets built and what the code and brief don't settle; "
                      + "most steps need one or none.",
                  "   " + planningSelfReview,
                  "   The person reviews it in \(Brand.name): unticks steps they don't want, adds notes, and answers or accepts each prediction. Each task gets the outcome.",
                  "4. Then tell the person, in one line: \u{201C}The plan is ready to review: in \(Brand.name), press Review Plan in the banner at the top of the window (or open \(product.name) › Work › Needs you).\u{201D} and stop. Until \(Brand.name) or the person gives the go-ahead, change no code and no file other than `\(relativePath)`.",
                  "5. Stop after writing the plan. ForgeDeck will save approved task files and dispatch one task at a time with a checkpoint reporting contract. Do not start implementation from this planning session.",
                  "Do not push, deploy, or open, close, or comment on GitHub issues."]
        return lines.joined(separator: "\n")
    }

    /// What to report as each step finishes, for both execute messages.
    static func progressInstruction(_ plan: FeaturePlan) -> String {
        "After each step, run the tests, then add {\"plan\": \"\(plan.id.uuidString)\", \"step\": \"<step id>\", \"summary\": \"One sentence: what changed.\"} "
            + "to the \"steps\" list in `\(IssueReports.relativePath)` in this folder, keeping what is already there; "
            + "\(Brand.name) ticks the step off. Report only steps that are really finished."
    }

    /// One line, typed into the agent's running terminal: a newline would send it early.
    public static func executeMessage(_ plan: FeaturePlan, note: String?) -> String {
        let flat = { (text: String) in text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") }
        let chosen = plan.chosenSteps.map { "\($0.id) (\(flat($0.title)))" }.joined(separator: ", ")
        let skipped = plan.steps.filter(\.isSkipped).map(\.id)
        var text = "\(Brand.name): the plan \(plan.id.uuidString) is approved. Do these steps in order: \(chosen)."
        if !skipped.isEmpty { text += " Skip step\(skipped.count == 1 ? "" : "s") \(skipped.joined(separator: ", ")); don't do them." }
        let notes = plan.chosenSteps.compactMap { step in step.note.flatMap { $0.isEmpty ? nil : "step \(step.id): \(flat($0))" } }
        if !notes.isEmpty { text += " My notes: " + notes.joined(separator: "; ") + "." }
        let decisions = plan.chosenSteps.flatMap { step in (step.questions ?? []).map { "step \(step.id): \(flat($0.question)) → \(flat($0.outcome))" } }
        if !decisions.isEmpty { text += " Decisions (mine, or your predictions I left): " + decisions.joined(separator: "; ") + "." }
        if let note, !note.isEmpty { text += " Overall: \(flat(note))" + (note.hasSuffix(".") ? "" : ".") }
        return text + " " + progressInstruction(plan) + " Do not push, deploy, or touch GitHub issues."
    }

    /// The first message of a new session when the planning terminal is gone: the whole plan, then the go-ahead.
    public static func executePrompt(_ plan: FeaturePlan, note: String?, product: Product) -> String {
        var lines = ["\(Brand.name) sends an approved plan for \(product.name): \u{201C}\(plan.name)\u{201D}."]
        if let summary = plan.summary { lines += [summary] }
        lines += ["", "Steps to do, in order:"]
        for step in plan.chosenSteps {
            lines.append("\(step.id). \(step.title)" + (step.detail.map { " — \($0)" } ?? ""))
            if let files = step.files, !files.isEmpty { lines.append("   Files: " + files.joined(separator: ", ")) }
            if let note = step.note, !note.isEmpty { lines.append("   The person's note: " + note) }
            if let decisions = step.decisionLines { lines.append("   Decisions:\n" + decisions.split(separator: "\n").map { "   " + $0 }.joined(separator: "\n")) }
        }
        let skipped = plan.steps.filter(\.isSkipped)
        if !skipped.isEmpty { lines += ["", "Left out, don't do: " + skipped.map { "\($0.id). \($0.title)" }.joined(separator: "; ")] }
        if let note, !note.isEmpty { lines += ["", "The person's note: " + note] }
        lines += ["", "Read the code first. " + progressInstruction(plan), "Do not push, deploy, or open, close, or comment on GitHub issues."]
        return lines.joined(separator: "\n")
    }

    /// One line, typed into the planning terminal, when ForgeDeck can't use the plan file the agent wrote.
    public static func fixMessage(_ plan: FeaturePlan, problems: [String]) -> String {
        let relativePath = PlanWorkspace.path(plan) + "/proposal.json"
        let list = problems.prefix(5).map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " ")
        return "\(Brand.name) can't show the plan \(plan.id.uuidString) yet: \(list) Fix `\(relativePath)` with the same plan ID, "
            + "then tell the person the plan is ready to review: in \(Brand.name), press Review Plan in the banner at the top of the window. Change no code."
    }

    /// One line, typed into the running terminal: what to change in the plan.
    public static func reviseMessage(_ plan: FeaturePlan, note: String) -> String {
        let relativePath = PlanWorkspace.path(plan) + "/proposal.json"
        let flat = note.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let steps = plan.steps.compactMap { step in step.note.flatMap { $0.isEmpty ? nil : "step \(step.id): \($0)" } }
            .map { $0.replacingOccurrences(of: "\n", with: " ") }
        var text = "\(Brand.name): please revise the plan \(plan.id.uuidString)."
        if !flat.isEmpty { text += " \(flat)" + (flat.hasSuffix(".") ? "" : ".") }
        if !steps.isEmpty { text += " Notes on steps: " + steps.joined(separator: "; ") + "." }
        let skipped = plan.steps.filter(\.isSkipped).map(\.id)
        if !skipped.isEmpty { text += " I unticked step\(skipped.count == 1 ? "" : "s") \(skipped.joined(separator: ", "))." }
        let answered = plan.steps.flatMap { step in (step.questions ?? []).filter(\.isAnswered).map { "step \(step.id): \($0.question) → \($0.outcome)" } }
            .map { $0.replacingOccurrences(of: "\n", with: " ") }
        if !answered.isEmpty { text += " My answers to your questions: " + answered.joined(separator: "; ") + "; build them into the steps." }
        let added = plan.steps.filter { $0.added == true }.map { "\($0.id) (\($0.title))" }
        if !added.isEmpty {
            text += " I added step\(added.count == 1 ? "" : "s") \(added.joined(separator: ", ")); keep \(added.count == 1 ? "it" : "them") in the new version"
                + " (details in `\(PlanWorkspace.path(plan))/plan.json`)."
        }
        return text + " Write the new version to `\(relativePath)` with the same plan ID, and change no code until \(Brand.name) sends the go-ahead."
    }
}

/// Step titles and numbers as the person reads them.
public enum StepTitles {
    /// The title without its own id repeated at the start: "S01 · Freeze the contract" with id S01 reads
    /// "Freeze the contract". A title that is only the id stays as it is.
    public static func withoutID(_ title: String, id: String) -> String {
        guard !id.isEmpty, title.count > id.count, title.lowercased().hasPrefix(id.lowercased()) else { return title }
        let rest = title.dropFirst(id.count)
        guard let first = rest.first, !(first.isLetter || first.isNumber) else { return title }
        let trimmed = rest.drop { $0.isWhitespace || "·:-–—.|)".contains($0) }
        return trimmed.isEmpty ? title : String(trimmed)
    }

    /// A task id for a step that task `task` adds: S07a, S07b, and so on, so the plan reads which task asked for it.
    public static func childID(of task: String, in plan: FeaturePlan) -> String {
        let base = String(task.prefix(18))
        for letter in "abcdefghijklmnopqrstuvwxyz" where !plan.steps.contains(where: { $0.id == base + String(letter) }) {
            return base + String(letter)
        }
        return base + "z"
    }

    /// The same task in other words? Case, spacing, and closing punctuation don't count.
    public static func same(_ a: String, _ b: String) -> Bool { normalized(a) == normalized(b) }

    static func normalized(_ title: String) -> String {
        title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".!;:, "))
    }
}

public extension FeaturePlan.Step {
    /// The title as shown: without the id repeated at its start.
    var shownTitle: String { StepTitles.withoutID(title, id: id) }
}

public extension FeaturePlan {
    /// The step's place in the plan, from 1, as the person counts it.
    func number(of step: Step) -> Int { (steps.firstIndex { $0.id == step.id } ?? steps.count) + 1 }
}
