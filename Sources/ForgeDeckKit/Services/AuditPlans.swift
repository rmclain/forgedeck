import Foundation

// Two ways a plan grows besides the person's own edits.
//
// Audit plans: the Plans tab offers a UI/UX review, a security audit, and (for a game) a gameplay review next to a
// feature brief. Each is an ordinary plan: the agent audits the code and the running product, then writes steps that
// fix what it found, which the person reviews, edits, and runs like any other plan.
//
// Plan changes from a running task: a task's checkpoint may add tasks after it, or change later tasks that haven't
// finished. ForgeDeck checks and applies each change once, marks it with the task that asked, and tells the person.

/// What a task's agent asks to change in its plan, in its checkpoint's "planChanges".
public struct PlanChanges: Codable, Hashable, Sendable {
    public struct Add: Codable, Hashable, Sendable {
        public var title: String
        public var detail: String?
        /// The task to place it after. Missing, or a task before the one asking: right after the asking task.
        public var after: String?

        public init(title: String, detail: String? = nil, after: String? = nil) {
            self.title = title
            self.detail = detail
            self.after = after
        }
    }

    public struct Edit: Codable, Hashable, Sendable {
        public var task: String
        public var title: String?
        public var detail: String?

        public init(task: String, title: String? = nil, detail: String? = nil) {
            self.task = task
            self.title = title
            self.detail = detail
        }
    }

    public var add: [Add]?
    public var edit: [Edit]?

    /// The most tasks one task may add, over all its checkpoints.
    public static let maxAddsPerTask = 5

    public init(add: [Add]? = nil, edit: [Edit]? = nil) {
        self.add = add
        self.edit = edit
    }

    public var isEmpty: Bool { (add ?? []).isEmpty && (edit ?? []).isEmpty }

    /// What applying changed, and why anything was left out, for the toast and the audit log.
    public struct Outcome: Hashable, Sendable {
        public var plan: FeaturePlan
        public var added: [String] = []
        public var edited: [String] = []
        public var refused: [String] = []
        public var changed: Bool { !added.isEmpty || !edited.isEmpty }
    }

    /// Applies the changes task `task` asked for in run `run`. Only a running plan changes; only the asking task and tasks
    /// after it that haven't finished; never a step the person wrote or edited. A change already applied is skipped, so
    /// reading the same checkpoint again changes nothing, even from a fresh session that carried the changes over, and a
    /// later edit by the person is not overwritten. A new task gets an id from the task that asked: S07a, S07b.
    public static func apply(_ changes: PlanChanges, task: String, run: UUID, to plan: FeaturePlan) -> Outcome {
        var outcome = Outcome(plan: plan)
        guard plan.phase == .executing, plan.steps.contains(where: { $0.id == task }) else { return outcome }
        var applied = Set(plan.appliedAgentChanges ?? [])
        // Keyed by task, not run: a resumed task's fresh session keeps the earlier session's planChanges in its checkpoint.
        func key(_ parts: String...) -> String { ([task] + parts).joined(separator: "|") }
        func position(of id: String) -> Int? { outcome.plan.steps.firstIndex { $0.id == id } }

        for add in changes.add ?? [] {
            let title = add.title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let k = key("add", StepTitles.normalized(title))
            guard !applied.contains(k), !applied.contains([run.uuidString, "add", title.lowercased()].joined(separator: "|")) else { continue }
            guard !title.isEmpty else { outcome.refused.append("A new task had no title."); continue }
            // The plan already has it: an earlier session added it, or another task planned the same work.
            if outcome.plan.steps.contains(where: { !$0.isDone && StepTitles.same($0.shownTitle, title) }) { applied.insert(k); continue }
            guard outcome.plan.steps.filter({ $0.addedByTask == task }).count < maxAddsPerTask else {
                outcome.refused.append("Task \(task) already added \(maxAddsPerTask) tasks."); continue
            }
            guard let current = position(of: task) else { break }
            // After the named task when it comes later; else after the asking task and the tasks it added before.
            var index = current + 1
            if let after = add.after, let named = position(of: after), named >= current {
                index = named + 1
            } else {
                while index < outcome.plan.steps.count, outcome.plan.steps[index].addedByTask == task { index += 1 }
            }
            let anchor = index > 0 ? outcome.plan.steps[index - 1].id : nil
            var edited = outcome.plan
            edited.phase = .ready   // addStep places a step at the end or after an anchor; the plan's phase is restored below.
            switch FeaturePlans.addStep(to: edited, title: title, detail: add.detail ?? "", after: anchor,
                                        id: StepTitles.childID(of: task, in: outcome.plan)) {
            case .failure(let problem): outcome.refused.append("\u{201C}\(title)\u{201D}: \(problem.message)")
            case .success(var next):
                next.phase = plan.phase
                let before = Set(outcome.plan.steps.map(\.id))
                if let i = next.steps.firstIndex(where: { !before.contains($0.id) }) {
                    next.steps[i].added = nil
                    next.steps[i].addedByTask = task
                    outcome.added.append(next.steps[i].id)
                }
                outcome.plan = next
                applied.insert(k)
            }
        }

        for edit in changes.edit ?? [] {
            let k = key("edit", edit.task, edit.title ?? "", edit.detail ?? "")
            guard !applied.contains(k) else { continue }
            guard let current = position(of: task), let target = position(of: edit.task) else {
                outcome.refused.append("There is no task \(edit.task) to change."); continue
            }
            let step = outcome.plan.steps[target]
            guard target >= current else { outcome.refused.append("Task \(edit.task) comes before task \(task); only this task and later ones can change."); continue }
            guard step.added != true, step.editedByPerson != true else {
                outcome.refused.append("Task \(edit.task) was written or edited by the person, so it stays as they wrote it."); continue
            }
            guard edit.title != nil || edit.detail != nil else { continue }
            switch FeaturePlans.editStep(edit.task, title: edit.title, detail: edit.detail, in: outcome.plan) {
            case .failure(let problem): outcome.refused.append("Task \(edit.task): \(problem.message)")
            case .success(var next):
                next.steps[target].editedByTask = task
                outcome.plan = next
                outcome.edited.append(edit.task)
                applied.insert(k)
            }
        }
        if applied != Set(plan.appliedAgentChanges ?? []) { outcome.plan.appliedAgentChanges = applied.sorted() }
        return outcome
    }
}

/// The audits the Plans tab offers as plans.
public enum AuditPlans {
    /// The plan types offered for a product, the feature brief first. Gameplay only for a game.
    public static func focuses(for kind: ProductKind) -> [PlanReviewFocus] {
        kind == .game ? [.experience, .gameplay, .security] : [.experience, .security]
    }

    public static func title(_ focus: PlanReviewFocus) -> String {
        switch focus {
        case .experience: "UI/UX review"
        case .gameplay: "Gameplay review"
        case .security: "Security audit"
        case .bestPractices: "Best practices review"
        }
    }

    /// What the picker says each audit does.
    public static func summary(_ focus: PlanReviewFocus, kind: ProductKind) -> String {
        switch focus {
        case .experience: "The agent looks at \(kind == .game ? "the game" : "the product") as \(kind.audience) see it, with screenshots or a play session, and plans fixes for what gets in their way."
        case .gameplay: "The agent plays the core loop and reads the game code, then plans changes that make the first session and the loop more fun."
        case .security: "The agent audits the code for the risks that matter for \(article(kind)) and plans fixes, most severe first."
        case .bestPractices: "The agent reviews the code against its own conventions and plans the changes that pay off most."
        }
    }

    /// The kind's name in a sentence: lowercase, except a word that is all capitals or mixed (SaaS, API).
    static func lower(_ title: String) -> String {
        title.split(separator: " ").map { word in
            word.dropFirst().contains(where: \.isUppercase) ? String(word) : word.lowercased()
        }.joined(separator: " ")
    }

    static func article(_ kind: ProductKind) -> String {
        let name = lower(kind.title)
        if kind == .other { return "this product" }
        return (["a", "e", "i", "o", "u"].contains(name.prefix(1).lowercased()) && kind != .saas ? "an " : "a ") + name
    }

    /// The brief for an audit plan. It goes to the planning agent like a feature brief, so the plan, its review,
    /// and its tasks work as usual. `focus` is what the person typed to narrow it, if anything.
    public static func request(_ audit: PlanReviewFocus, kind: ProductKind, product: Product, focus: String) -> String {
        let checklist = audit.checklist(kind).map { "- " + $0 }.joined(separator: "\n")
        let narrowed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = ["# \(title(audit)) of \(product.name)", "",
                     "Audit \(product.name) (\(lower(kind.title))) as \(audit.role(kind)), then plan the fixes. "
                        + "This is a plan, not a report: every step fixes something you found, and nothing is built until the person approves it."]
        if !narrowed.isEmpty { lines += ["", "The person asked to focus on:", narrowed] }
        lines += ["", "Look at:", checklist, "", "How to work:",
                  "- Keep the context small. Start from the repo map in your context file, or the knowledge graph when there is one, "
                    + "and read only the files the audit needs. Don't read the whole codebase or the whole pack."]
        switch audit {
        case .experience, .gameplay:
            lines.append("- See it as \(kind.audience) do. You decide how, from what this project and your session can do: "
                         + (kind == .game ? "play a short session and capture what the player sees, or read the scenes and UI code when you can't run it. "
                                          : "take screenshots of the main screens with the project's own snapshot script, a browser tool, or the simulator, or read the views when you can't run it. ")
                         + "Say in the plan's summary which you did.")
        case .security, .bestPractices:
            lines.append("- Read the code paths that handle the risks above: entry points, authentication, input, storage, secrets, and dependencies. Run read-only checks only.")
        }
        lines += ["- Group findings into steps by area, most severe first. Each step's detail names the finding, where it is (files), why it matters, "
                    + "the fix, and how to check it is fixed. Leave out anything that is fine; say so in the summary instead.",
                  "- Put findings you could not confirm under questions, and anything risky to change under risks.",
                  "- Change no code and write no other file while auditing."]
        return lines.joined(separator: "\n")
    }
}
