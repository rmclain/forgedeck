import AppKit
import ForgeDeckKit
import SwiftUI

// Plans in the Issues tab. Plan with the agent asks it for a step-by-step plan and nothing else; the plan shows up
// here as a checklist. Execute sends the ticked steps and notes to the agent, Revise sends notes back for a new
// version, Discard removes it. Steps tick off as the agent reports them, and the plan moves to Done.

extension AppModel {
    func plans(_ product: Product) -> [FeaturePlan] { product.plans ?? [] }

    func plan(_ id: UUID, in productID: UUID) -> FeaturePlan? {
        product(productID)?.plans?.first { $0.id == id }
    }

    @discardableResult
    func savePlanWorkspace(_ plan: FeaturePlan, checkout: LocalCheckout) -> Bool {
        do { try PlanWorkspace.save(plan, folder: checkout.path); return true }
        catch { show("Could not save plan files: \(error.localizedDescription)", isError: true); return false }
    }

    /// Starts the first unfinished task: in a fresh agent session, or typed into the agent terminal already open.
    /// - program: the agent to start the task with, when the overseer picked one; else the agent the task last ran
    ///   with, else the product's.
    /// - model: the model to start it with, when the person picked one; else the model the task last ran with on the
    ///   same agent, else the agent's model for the product.
    func startNextPlanTask(_ plan: FeaturePlan, in product: Product, note: String? = nil, inOpenTerminal: Bool = false, program chosen: String? = nil,
                           model chosenModel: String? = nil) {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id),
              let step = current.chosenSteps.first(where: { !$0.isDone }),
              let checkout = checkout(for: product) else { return }
        if let active = terminals.sessions(for: product.id).last(where: { $0.title.hasPrefix("Task:") && $0.isRunning }),
           !(planCheckpoints[product.id] ?? []).contains(where: {
               $0.written >= active.startedAt && $0.checkpoint.status != .working
           }) {
            let anyway = inOpenTerminal ? "or use Start Next Task for a fresh session." : "or close that terminal to start the next task anyway."
            if let problem = checkpointProblem(current, in: product) {
                show("Task \(problem.task)'s checkpoint can't be read: \(problem.problem) Use Send to Agent on the plan, \(anyway)", isError: true)
            } else {
                show("Task \(active.title.dropFirst(6)) is still running and hasn't reported finished. Wait for its checkpoint, \(anyway)", isError: true)
            }
            terminals.select(active)
            return
        }
        let open = agentSession(product).flatMap { $0.isRunning ? $0 : nil }
        if inOpenTerminal, open == nil {
            return show("No agent terminal is open for \(product.name). Use Start Next Task to open one.", isError: true)
        }
        guard savePlanWorkspace(current, checkout: checkout) else { return }
        let program = chosen ?? step.agent.flatMap { ExecutableLocator.find($0) == nil ? nil : $0 } ?? portfolio.agentProgram(for: product)
        // A model picked now wins; a model picked for an earlier run of this task stays while the agent does.
        let taskModel = AgentModelOption.clean(chosenModel) ?? (program == (step.agent ?? portfolio.agentProgram(for: product)) ? step.model : nil)
        let run: UUID
        do { run = try PlanWorkspace.prepareTask(current, step: step, folder: checkout.path, note: note, base: GitHead.read(checkout.path), agent: program) }
        catch { return show("Could not start task: \(error.localizedDescription)", isError: true) }
        // Read before the update: the closure runs while `portfolio` is being written, and reading it there traps.
        let productAgent = portfolio.agentProgram(for: product)
        updatePlan(current.id, in: product.id) { plan in
            guard let index = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
            plan.steps[index].agent = program == productAgent && plan.steps[index].agent == nil ? nil : program
            plan.steps[index].model = taskModel
            plan.steps[index].waitUntil = nil
        }
        if inOpenTerminal, let open {
            open.view.pasteText(PlanWorkspace.taskLine(current, step: step))
            // The paste lands asynchronously; Return goes after it.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                open.send("\r")
            }
            watchAgentFiles(product) { [weak open] in open?.isRunning == true }
            terminals.select(open)
            let running = taskRuns[open.id]?.program ?? portfolio.agentProgram(for: product)
            taskRuns[open.id] = TaskRun(productID: product.id, planID: current.id, stepID: step.id, program: running, run: run, sessionID: open.id)
            record("plan.task.start", product: product, detail: "task=\(step.id) into=running")
            return show("Sent task \(step.id) to the open \(AgentCatalog.name(portfolio.agentProgram(for: product))) terminal.")
        }
        let session = startSetupAgent(product, checkout: checkout,
                                      prompt: PlanWorkspace.taskPrompt(current, step: step, run: run, note: note),
                                      title: "Task: " + shortTitle(step.shownTitle), audit: "plan.task.start", program: program, model: taskModel)
        if let session {
            taskRuns[session.id] = TaskRun(productID: product.id, planID: current.id, stepID: step.id, program: program, run: run, sessionID: session.id)
        }
    }

    /// True when an agent terminal for the product is open, so a task can be typed into it.
    func hasOpenAgentTerminal(_ product: Product) -> Bool { agentSession(product)?.isRunning == true }

    /// The plan made from an issue that is not finished yet, if any.
    func openPlan(for issue: ProductIssue, in product: Product) -> FeaturePlan? {
        plans(product).last { $0.linkedIssueIDs.contains(issue.id) && $0.phase != .done }
    }

    func updatePlan(_ id: UUID, in productID: UUID, _ change: (inout FeaturePlan) -> Void) {
        update(productID) { product in
            guard let index = product.plans?.firstIndex(where: { $0.id == id }) else { return }
            change(&product.plans![index])
        }
    }

    /// Records a new plan waiting for the agent. Separate from starting the agent so the self-test can use it.
    @discardableResult
    func beginPlan(_ request: String, issue: ProductIssue?, in product: Product) -> FeaturePlan? {
        beginPlan(request, issues: issue.map { [$0] } ?? [], in: product)
    }

    @discardableResult
    func beginPlan(_ request: String, issues: [ProductIssue], in product: Product) -> FeaturePlan? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !product.isDemo, !text.isEmpty else { return nil }
        guard request.count <= PlanWorkspace.maxBriefCharacters else {
            show("The brief exceeds 250,000 characters. Split it into separate features.", isError: true)
            return nil
        }
        var plan = FeaturePlan(request: request, issueID: issues.count == 1 ? issues.first?.id : nil)
        if issues.count > 1 { plan.issueIDs = issues.map(\.id) }
        plan.startedWith = portfolio.agentProgram(for: product)
        guard let checkout = checkout(for: product), savePlanWorkspace(plan, checkout: checkout) else { return nil }
        update(product.id) { $0.plans = ($0.plans ?? []) + [plan] }
        record("plan.request", product: product, detail: issues.isEmpty ? "" : "from=issue count=\(issues.count)")
        return plan
    }

    /// Plan with the agent: it reads the code, may ask questions, and writes the plan. It changes nothing else.
    /// One plan for several selected items. Items that already have an open plan are left out and named.
    func planIssues(_ issues: [ProductIssue], in product: Product) {
        guard !issues.isEmpty else { return }
        if issues.count == 1, let issue = issues.first {
            return planFeature(issue.notes.isEmpty ? issue.title : issue.title + "\n" + issue.notes, issue: issue, in: product)
        }
        guard let checkout = checkout(for: product) else { return }
        let planned = issues.filter { openPlan(for: $0, in: product) != nil }
        let fresh = issues.filter { openPlan(for: $0, in: product) == nil }
        guard !fresh.isEmpty else { return show("Every selected item already has a plan. Review them under Plans.") }
        if fresh.count == 1, let issue = fresh.first {
            planFeature(issue.notes.isEmpty ? issue.title : issue.title + "\n" + issue.notes, issue: issue, in: product)
        } else {
            guard let plan = beginPlan(FeaturePlans.request(for: fresh), issues: fresh, in: product) else { return }
            startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(plan, issues: fresh, product: product),
                            title: "Plan: \(fresh.count) issues", audit: "plan.start")
            route = .product(product.id)
            productTab = .plans
        }
        if !planned.isEmpty {
            show("Left out \(planned.count) item\(planned.count == 1 ? "" : "s") that already \(planned.count == 1 ? "has a plan" : "have plans").")
        }
    }

    func planFeature(_ request: String, issue: ProductIssue? = nil, in product: Product) {
        guard let checkout = checkout(for: product) else { return }
        if let issue, let existing = openPlan(for: issue, in: product) {
            if existing.phase == .ready { sheet = .plan(productID: product.id, planID: existing.id) }
            return show("\u{201C}\(issue.title)\u{201D} already has a plan: \(phaseText(existing, in: product)).")
        }
        guard let plan = beginPlan(request, issue: issue, in: product) else { return }
        startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(plan, issue: issue, product: product),
                        title: "Plan: " + shortTitle(plan.name), audit: "plan.start")
        route = .product(product.id)
        productTab = .plans
    }

    /// A new project's kickoff: the plan is recorded but held back, and the agent suggests skills first.
    /// Start Planning then opens a fresh session, which loads the skills the person installed.
    /// A starter kit already wrote its skills, so no agent is needed to suggest them.
    func planAfterSkills(_ request: String, in product: Product, kit: StarterKit? = nil) {
        guard let plan = beginPlan(request, issue: nil, in: product) else { return }
        updatePlan(plan.id, in: product.id) { $0.waitingForSkills = true }
        if let kit, !kit.skills.isEmpty {
            Task { await reloadAgentFiles(product) }
            show("The \(kit.title) kit suggests \(kit.skillCount). Install the ones you want on the Plans tab, then press Start Planning.")
        } else {
            suggestSkills(product, brief: request)
        }
        route = .product(product.id)
        productTab = .plans
    }

    /// Ends the wait for skills and starts the planning agent in a fresh session.
    func startPlanning(_ plan: FeaturePlan, in product: Product) {
        guard !product.isDemo, let checkout = checkout(for: product), plan.waitingForSkills == true else { return }
        updatePlan(plan.id, in: product.id) { $0.waitingForSkills = nil; $0.requestedAt = .now }
        guard let current = self.plan(plan.id, in: product.id), savePlanWorkspace(current, checkout: checkout) else { return }
        // The skills session is done; a fresh one loads what was installed.
        for session in terminals.sessions(for: product.id) where session.title.hasPrefix("Suggest Skills") && session.isRunning {
            terminals.close(session)
        }
        startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(current, issue: nil, product: product),
                        title: "Plan: " + shortTitle(current.name), audit: "plan.start")
    }

    private func shortTitle(_ text: String) -> String { text.count > 28 ? String(text.prefix(27)) + "…" : text }

    /// Copies a usable plan file into the plan that asked for it, and says so.
    func applyPlanFiles(_ files: [PlanFile], to productID: UUID) {
        guard !files.isEmpty, let product = product(productID), !product.isDemo, let plans = product.plans,
              plans.contains(where: { $0.phase == .planning }) else { return }
        let result = FeaturePlans.applyFiles(files, to: plans)
        guard !result.ready.isEmpty else { return }
        if let checkout = checkout(for: product) {
            for plan in result.ready { guard savePlanWorkspace(plan, checkout: checkout) else { return } }
        }
        update(productID) { $0.plans = result.plans }
        for plan in result.ready {
            record("plan.ready", product: product, detail: "steps=\(plan.steps.count)")
        }
        let plan = result.ready[0]
        show("The plan \u{201C}\(plan.name)\u{201D} is ready: \(plan.steps.count) steps. Press Review Plan in the banner at the top, or open \(product.name) › Work.")
        // A plan asked to start on its own (from the paired Mac) is approved as it is and starts now; no critique.
        let starting = FeaturePlans.toStartOnReady(result.ready)
        for plan in starting { startWhenReady(plan, in: productID) }
        // A plan's first version gets the experience critic; a revision keeps its critique until the person asks again.
        if overseerSettings.critiquePlans {
            for ready in result.ready where ready.critique == nil && !starting.contains(where: { $0.id == ready.id }) {
                startCritique(ready, in: self.product(productID) ?? product)
            }
        }
    }

    /// Approves a plan that was asked to start once written, and starts its first task, through plan.start's own checks
    /// (a missing input file leaves it ready to review, and says why).
    private func startWhenReady(_ plan: FeaturePlan, in productID: UUID) {
        updatePlan(plan.id, in: productID) { $0.startWhenReady = nil }
        guard let product = product(productID) else { return }
        let started = dispatchIPC(IPCRequest(method: "plan.start", params: ["product": .string(product.slug), "plan": .string(plan.id.uuidString),
                                                                             "autoContinue": .bool(plan.autoContinue == true)], source: "start-when-ready"))
        record("plan.start_when_ready", product: product, detail: "unattended=\(plan.autoContinue == true)", outcome: started.ok ? "ok" : "failed")
        let approved = self.plan(plan.id, in: productID)?.phase == .executing
        let reason = (started.error ?? "unknown").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        show(started.ok ? "\u{201C}\(plan.name)\u{201D} is written and started\(plan.autoContinue == true ? ", unattended" : "")."
             : approved ? "\u{201C}\(plan.name)\u{201D} is approved, but its first task didn't start: \(reason). Start it in \(product.name) › Work."
             : "\u{201C}\(plan.name)\u{201D} is ready but didn't start: \(reason). Review it in \(product.name) › Work.",
             isError: !started.ok)
    }

    /// Ticks off the steps the agent reported. A finished plan moves to Done, with the issue it came from.
    func applyPlanProgress(_ reports: [IssueReports.Report], to productID: UUID) {
        guard reports.contains(where: { !$0.steps.isEmpty }), let product = product(productID), !product.isDemo,
              let plans = product.plans, plans.contains(where: { $0.phase == .executing || $0.phase == .ready }) else { return }
        let result = FeaturePlans.applyProgress(reports, to: plans)
        guard result.stepsDone > 0 else { return }
        let finishedIssues = Set(result.finished.flatMap(\.linkedIssueIDs))
        update(productID) { product in
            product.plans = result.plans
            for index in (product.issues ?? []).indices where finishedIssues.contains(product.issues![index].id) && !product.issues![index].isDone {
                let plan = result.finished.first { $0.linkedIssueIDs.contains(product.issues![index].id) }
                product.issues![index].isDone = true
                product.issues![index].doneAt = .now
                product.issues![index].doneBy = plan?.startedWith
                product.issues![index].doneSummary = plan.map { "Done with the plan \u{201C}\($0.name)\u{201D}: \($0.progress.total) steps." }
            }
        }
        if let checkout = checkout(for: product) {
            for plan in result.plans where plan.phase != .planning { _ = savePlanWorkspace(plan, checkout: checkout) }
        }
        record("plan.progress", product: product, detail: "steps=\(result.stepsDone) finished=\(result.finished.count)")
        if let finished = result.finished.first {
            show("\(AgentCatalog.name(finished.startedWith ?? portfolio.agentProgram(for: product))) finished the plan \u{201C}\(finished.name)\u{201D}. Moved to Done."
                 + gitHubHint(finished.linkedIssueIDs.compactMap { id in product.issues?.first { $0.id == id } }))
        } else if let current = result.plans.first(where: { $0.phase == .executing }) {
            let waiting = current.chosenSteps.filter(\.needsCheck).count
            show("\(current.progress.done) of \(current.progress.total) steps done in \u{201C}\(current.name)\u{201D}."
                 + (waiting == 0 ? "" : " \(Self.count(waiting, "task")) \(waiting == 1 ? "needs" : "need") your check."))
        }
        // Say it once, when the check arrives: the plan goes on, and this is what it leaves for the person.
        for plan in result.plans {
            for step in plan.chosenSteps where step.needsCheck && plans.first(where: { $0.id == plan.id })?.steps.first(where: { $0.id == step.id })?.isDone == false {
                overseerNote("Task \(step.id) of \(product.name) is built and needs your check: \(step.personCheck?.action ?? "")", product: product)
            }
        }
        continuePlans(before: plans, after: result.plans, in: productID)
    }

    /// For each plan set to continue automatically whose task just finished: ends the finished task's terminal
    /// and starts the next task in a fresh session.
    private func continuePlans(before: [FeaturePlan], after: [FeaturePlan], in productID: UUID) {
        for plan in after {
            guard let next = plan.taskToContinue, let old = before.first(where: { $0.id == plan.id }),
                  old.progress.done < plan.progress.done, let product = product(productID) else { continue }
            let open = terminals.sessions(for: productID)
            let finished = open.filter { $0.title.hasPrefix("Task:") && $0.isRunning }
            // Continuing on its own: the new terminal shows only if you are on this product (or every product's terminals).
            terminals.quietly { startNextPlanTask(plan, in: product) }
            guard let started = terminals.sessions(for: productID).last(where: { session in !open.contains { $0 === session } }) else { continue }
            // The finished agent is idle at its prompt; its report is in the plan, so its terminal can go.
            for session in finished { terminals.close(session) }
            terminals.quietly { terminals.select(started) }
            record("plan.task.continue", product: product, detail: "task=\(next.id)")
            show("Task finished. Started task \(plan.number(of: next)) of \(plan.steps.count) automatically: \(next.shownTitle)")
        }
    }

    /// For each plan set to continue automatically whose current task the agent paused (its context ran low):
    /// ends that terminal and picks the task up again in a fresh session, from its checkpoint, up to a limit.
    func resumePausedTasks(_ reports: [PlanWorkspace.Report], in productID: UUID) {
        guard let product = product(productID), !product.isDemo else { return }
        for plan in product.plans ?? [] {
            guard let step = PlanWorkspace.taskToResume(plan, reports: reports) else { continue }
            let count = (step.resumes ?? 0) + 1
            updatePlan(plan.id, in: productID) { plan in
                if let index = plan.steps.firstIndex(where: { $0.id == step.id }) { plan.steps[index].resumes = count }
            }
            terminals.quietly { restartPlanTask(plan, in: self.product(productID) ?? product, announce: false) }
            record("plan.task.resume", product: product, detail: "task=\(step.id) count=\(count)")
            show("Task \(step.id) paused with its context nearly full. Picked it up again in a fresh session (\(count) of \(PlanWorkspace.maxResumes)).")
        }
    }

    /// Ends the current task's terminal and starts the same task in a fresh session, which continues from its checkpoint.
    func restartPlanTask(_ plan: FeaturePlan, in product: Product, announce: Bool = true) {
        guard !product.isDemo else { return }
        for session in terminals.sessions(for: product.id) where session.title.hasPrefix("Task:") && session.isRunning {
            terminals.close(session)
        }
        startNextPlanTask(plan, in: product)
        if announce, let step = plan.chosenSteps.first(where: { !$0.isDone }) {
            record("plan.task.restart", product: product, detail: "task=\(step.id)")
        }
    }

    /// The person checked the task themselves (a manual play test the agent can't run): count it as done, and
    /// go on to the next task when the plan continues automatically.
    func markTaskDone(_ plan: FeaturePlan, step: FeaturePlan.Step, in product: Product) {
        guard !product.isDemo else { return }
        let reported = planCheckpoints[product.id]?.last { $0.checkpoint.plan == plan.id && $0.checkpoint.task == step.id }?.checkpoint.summary
        let summary = "Marked done by you." + (reported.map { " Agent reported: " + $0 } ?? "")
        record("plan.task.markdone", product: product, detail: "task=\(step.id)")
        applyPlanProgress([IssueReports.Report(entries: [], steps: [.init(plan: plan.id.uuidString, step: step.id, summary: summary, settlesCheck: true)], written: .now)],
                          to: product.id)
    }

    /// The person's check of a finished task failed: adds a step right after it with what they saw, which runs before
    /// any later task, and starts it when the plan continues automatically and no task is running.
    func failTaskCheck(_ plan: FeaturePlan, step: FeaturePlan.Step, note: String, in product: Product) {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id),
              let result = FeaturePlans.failCheck(step.id, note: note, in: current) else { return }
        savePlanEdit(result.plan, in: product, audit: nil)
        record("plan.task.checkfailed", product: product, detail: "task=\(step.id) fix=\(result.fix.id)")
        show("Added step \(result.fix.id) to fix it. It runs before the tasks after it.")
        guard !Runtime.isAutomated, result.plan.autoContinue == true, runningTask(result.plan) == nil else { return }
        terminals.quietly { startNextPlanTask(result.plan, in: self.product(product.id) ?? product) }
    }

    func setPlanOnLimit(_ plan: FeaturePlan, _ value: String?, in product: Product) {
        guard !product.isDemo else { return }
        updatePlan(plan.id, in: product.id) { $0.onLimit = value }
        record("plan.onlimit", product: product, detail: value ?? "default")
    }

    func setPlanReview(_ plan: FeaturePlan, _ on: Bool, in product: Product) {
        guard !product.isDemo else { return }
        updatePlan(plan.id, in: product.id) { $0.review = on == overseerSettings.reviewTasks ? nil : on }
        record("plan.review", product: product, detail: on ? "on" : "off")
    }

    func setAutoContinue(_ plan: FeaturePlan, _ on: Bool, in product: Product) {
        guard !product.isDemo else { return }
        updatePlan(plan.id, in: product.id) { $0.autoContinue = on ? true : nil }
        record("plan.autocontinue", product: product, detail: on ? "on" : "off")
    }

    /// Adds a step the person wrote to a plan being reviewed or running. True when it was added.
    @discardableResult
    func addPlanStep(_ plan: FeaturePlan, title: String, detail: String, in product: Product) -> Bool {
        if case .success = addPlanStep(plan, title: title, detail: detail, after: nil, before: nil, position: nil, in: product) { return true }
        return false
    }

    /// Adds a step at the end, after or before a step, or at a 1-based position. The new step's id, or why not.
    func addPlanStep(_ plan: FeaturePlan, title: String, detail: String, after: String?, before: String?, position: Int?,
                     in product: Product) -> Result<FeaturePlan.Step, FeaturePlans.EditProblem> {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id) else { return .failure(.missing) }
        switch FeaturePlans.addStep(to: current, title: title, detail: detail, after: after, before: before, position: position) {
        case .failure(let problem):
            show(problem.message, isError: true)
            return .failure(problem)
        case .success(let edited):
            savePlanEdit(edited, in: product, audit: "plan.step.add")
            let added = edited.steps.first { step in !current.steps.contains { $0.id == step.id } }
            return added.map { .success($0) } ?? .failure(.missing)
        }
    }

    /// Moves a step to a 1-based position. False when the plan or step is gone or not editable.
    @discardableResult
    func movePlanStep(_ plan: FeaturePlan, step: String, to position: Int, in product: Product) -> Bool {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id),
              let edited = FeaturePlans.moveStep(step, to: position, in: current) else { return false }
        savePlanEdit(edited, in: product, audit: "plan.step.move")
        return true
    }

    /// Rewrites a step that hasn't finished. When the person does it, a running task's agent won't change it after this;
    /// an agent's edit (MCP, or the command line run by an agent) leaves it open to later agent edits.
    func editPlanStep(_ plan: FeaturePlan, step: String, title: String, detail: String, in product: Product, byPerson: Bool = true) -> Bool {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id) else { return false }
        switch FeaturePlans.editStep(step, title: title, detail: detail, in: current) {
        case .failure(let problem): show(problem.message, isError: true); return false
        case .success(var edited):
            if byPerson, let index = edited.steps.firstIndex(where: { $0.id == step }) { edited.steps[index].editedByPerson = true }
            savePlanEdit(edited, in: product, audit: byPerson ? "plan.step.edit" : "plan.step.edit.agent")
            return true
        }
    }

    /// Applies the plan changes running tasks asked for in their checkpoints: new tasks after them, and edits to later
    /// tasks. Each change is applied once; the task files are written again so the next task reads the new plan.
    func applyAgentPlanChanges(_ reports: [PlanWorkspace.Report], to productID: UUID) {
        guard let product = product(productID) else { return }
        for report in reports {
            let checkpoint = report.checkpoint
            guard let changes = checkpoint.planChanges, !changes.isEmpty,
                  let plan = plan(checkpoint.plan, in: productID), plan.phase == .executing else { continue }
            let outcome = PlanChanges.apply(changes, task: checkpoint.task, run: checkpoint.run, to: plan)
            guard outcome.plan != plan else { continue }
            // One audit entry per change, with what changed, recorded below.
            savePlanEdit(outcome.plan, in: product, audit: nil)
            guard outcome.changed else { continue }
            record("plan.agent.change", product: product,
                   detail: "plan=\(plan.id.uuidString) task=\(checkpoint.task) added=\(outcome.added.joined(separator: ",")) edited=\(outcome.edited.joined(separator: ",")) refused=\(outcome.refused.count)")
            var parts: [String] = []
            if !outcome.added.isEmpty { parts.append("added \(outcome.added.count == 1 ? "task \(outcome.added[0])" : "\(outcome.added.count) tasks")") }
            if !outcome.edited.isEmpty { parts.append("changed \(outcome.edited.count == 1 ? "task \(outcome.edited[0])" : "\(outcome.edited.count) tasks")") }
            show("Task \(checkpoint.task) of \u{201C}\(plan.name)\u{201D} " + parts.joined(separator: " and ") + ". Review them under Plans.")
        }
    }

    /// An audit as a plan: the agent audits the product for the chosen focus and plans the fixes. It is then reviewed,
    /// edited, and run like any plan.
    func planAudit(_ audit: PlanReviewFocus, focus: String, in product: Product) {
        guard let checkout = checkout(for: product), let current = beginAuditPlan(audit, focus: focus, in: product) else { return }
        startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(current, issue: nil, product: product),
                        title: "Plan: " + AuditPlans.title(audit), audit: "plan.start")
        route = .product(product.id)
        productTab = .plans
    }

    /// Records an audit plan, waiting for the agent. Separate from starting the agent so the self-test can use it.
    @discardableResult
    func beginAuditPlan(_ audit: PlanReviewFocus, focus: String, in product: Product) -> FeaturePlan? {
        let request = AuditPlans.request(audit, kind: product.kind, product: product, focus: focus)
        guard let plan = beginPlan(request, issue: nil, in: product) else { return nil }
        updatePlan(plan.id, in: product.id) {
            $0.audit = audit.rawValue
            $0.title = AuditPlans.title(audit)
        }
        record("plan.audit", product: product, detail: "focus=\(audit.rawValue)")
        return self.plan(plan.id, in: product.id)
    }

    func removePlanStep(_ plan: FeaturePlan, step: String, in product: Product) {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id) else { return }
        switch FeaturePlans.removeStep(step, from: current) {
        case .failure(let problem): show(problem.message, isError: true)
        case .success(let edited):
            savePlanEdit(edited, in: product, audit: "plan.step.remove")
            if edited.phase == .done { show("Every remaining step is done, so the plan \u{201C}\(edited.name)\u{201D} moved to Done.") }
        }
    }

    func movePlanStep(_ plan: FeaturePlan, step: String, by offset: Int, in product: Product) {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id),
              let edited = FeaturePlans.moveStep(step, by: offset, in: current) else { return }
        savePlanEdit(edited, in: product, audit: "plan.step.move")
    }

    /// Stores an edited plan and rewrites its task files, so the next task dispatched sees the change.
    func savePlanEdit(_ edited: FeaturePlan, in product: Product, audit: String?) {
        updatePlan(edited.id, in: product.id) { $0 = edited }
        if let checkout = checkout(for: product) { _ = savePlanWorkspace(edited, checkout: checkout) }
        if let audit { record(audit, product: product, detail: "plan=\(edited.id.uuidString) steps=\(edited.steps.count)") }
    }

    /// Saves the person's choices, turns the left-out steps into issues, and marks the plan executing.
    /// Separate from sending so the self-test can use it.
    @discardableResult
    func recordExecution(_ planID: UUID, in product: Product, skipped: Set<String>, notes: [String: String],
                         answers: [String: String] = [:]) -> FeaturePlan? {
        guard !product.isDemo, var plan = plan(planID, in: product.id), plan.phase == .ready else { return nil }
        plan = FeaturePlans.applyAnswers(answers, to: plan)
        for index in plan.steps.indices {
            let id = plan.steps[index].id
            plan.steps[index].skipped = skipped.contains(id) ? true : nil
            let note = notes[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            plan.steps[index].note = note.isEmpty ? nil : String(note.prefix(1_000))
        }
        guard !plan.chosenSteps.isEmpty else { return nil }
        plan.phase = .executing
        plan.executedAt = .now
        let leftOut = plan.linkedIssueIDs.isEmpty ? [] : FeaturePlans.issuesForSkippedSteps(plan)
        let saved = plan
        update(product.id) { product in
            if let index = product.plans?.firstIndex(where: { $0.id == planID }) { product.plans![index] = saved }
            if !leftOut.isEmpty { product.issues = leftOut + (product.issues ?? []) }
        }
        let asked = FeaturePlans.questionCount(plan)
        record("plan.execute", product: product, detail: "steps=\(plan.chosenSteps.count) skipped=\(skipped.count) questions=\(asked.asked) answered=\(asked.answered)")
        return plan
    }

    /// Approves the selected tasks and starts a fresh session for the first unfinished task.
    func executePlan(_ planID: UUID, in product: Product, skipped: Set<String>, notes: [String: String], note: String,
                     answers: [String: String] = [:]) {
        guard let checkout = checkout(for: product), let existing = self.plan(planID, in: product.id),
              savePlanWorkspace(existing, checkout: checkout) else { return }
        var durableNotes = notes
        let overall = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overall.isEmpty {
            for step in existing.steps where !skipped.contains(step.id) {
                durableNotes[step.id] = [notes[step.id], "Overall: " + overall].compactMap { $0 }.joined(separator: "\n")
            }
        }
        guard let plan = recordExecution(planID, in: product, skipped: skipped, notes: durableNotes, answers: answers) else {
            return show("Tick at least one step to execute.", isError: true)
        }
        // The task files carry the decisions, so they are written again with the answers in them.
        guard savePlanWorkspace(plan, checkout: checkout) else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        startNextPlanTask(plan, in: product, note: trimmed)
        sheet = nil
    }

    /// Revise: sends the notes back and waits for a new version of the plan.
    func revisePlan(_ planID: UUID, in product: Product, skipped: Set<String>, notes: [String: String], note: String,
                    answers: [String: String] = [:]) {
        guard !product.isDemo, var plan = plan(planID, in: product.id), plan.phase == .ready else { return }
        plan = FeaturePlans.applyAnswers(answers, to: plan)
        for index in plan.steps.indices {
            plan.steps[index].skipped = skipped.contains(plan.steps[index].id) ? true : nil
            plan.steps[index].note = notes[plan.steps[index].id].flatMap { $0.isEmpty ? nil : $0 }
        }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = FeaturePlans.reviseMessage(plan, note: trimmed)
        let answeredSteps = plan.steps
        updatePlan(planID, in: product.id) { plan in
            plan.phase = .planning
            plan.requestedAt = .now
            plan.revisions = (plan.revisions ?? 0) + 1
            // Kept so the person's answers show again if the new version asks the same questions.
            for index in plan.steps.indices {
                let id = plan.steps[index].id
                plan.steps[index].questions = answeredSteps.first { $0.id == id }?.questions
            }
        }
        if let revised = self.plan(planID, in: product.id), let checkout = checkout(for: product) {
            guard savePlanWorkspace(revised, checkout: checkout) else { return }
        }
        let issues = plan.linkedIssueIDs.compactMap { id in product.issues?.first { $0.id == id } }
        sendToAgent(product, line: line,
                    prompt: FeaturePlans.planPrompt(plan, issues: issues, product: product) + "\n\nThis is a revision. " + line,
                    title: "Plan: " + shortTitle(plan.name), audit: "plan.revise",
                    done: "Asked \(AgentCatalog.name(portfolio.agentProgram(for: product))) to revise the plan.")
        sheet = nil
    }

    /// The newest unreadable checkpoint for a task of this plan that has no usable report written after it.
    func checkpointProblem(_ plan: FeaturePlan, in product: Product) -> PlanWorkspace.CheckpointProblem? {
        let reports = planCheckpoints[product.id] ?? []
        return (planCheckpointProblems[product.id] ?? []).last { problem in
            problem.plan == plan.id && plan.steps.first(where: { $0.id == problem.task })?.isDone != true
                && !reports.contains { $0.checkpoint.plan == plan.id && $0.checkpoint.task == problem.task && $0.written >= problem.written }
        }
    }

    /// Sends a checkpoint's problem to the task's agent, so it rewrites the file and the plan can move on.
    func askAgentToFixCheckpoint(_ plan: FeaturePlan, in product: Product, problem: PlanWorkspace.CheckpointProblem) {
        guard !product.isDemo else { return }
        let line = PlanWorkspace.fixMessage(plan, problem: problem)
        sendToAgent(product, line: line, prompt: line, title: "Task: " + shortTitle(plan.steps.first { $0.id == problem.task }?.title ?? problem.task),
                    audit: "plan.checkpoint.fix", done: "Sent the checkpoint problem to \(AgentCatalog.name(portfolio.agentProgram(for: product))).")
    }

    /// Sends the plan file's problems to the planning agent, so it fixes the file instead of saying the plan is ready.
    func askAgentToFixPlan(_ plan: FeaturePlan, in product: Product, problems: [String]) {
        guard !product.isDemo, plan.phase == .planning, !problems.isEmpty else { return }
        let line = FeaturePlans.fixMessage(plan, problems: problems)
        let issues = plan.linkedIssueIDs.compactMap { id in product.issues?.first { $0.id == id } }
        sendToAgent(product, line: line, prompt: FeaturePlans.planPrompt(plan, issues: issues, product: product) + "\n\n" + line,
                    title: "Plan: " + shortTitle(plan.name), audit: "plan.fix",
                    done: "Sent the plan file's problem to \(AgentCatalog.name(portfolio.agentProgram(for: product))).")
    }

    /// Types one line into the product's running agent and presses Return; with no agent running, starts one.
    private func sendToAgent(_ product: Product, line: String, prompt: String, title: String, audit: String, done: String) {
        guard let current = self.product(product.id), let checkout = checkout(for: current) else { return }
        if let session = agentSession(current), session.isRunning {
            session.view.pasteText(line)
            // The paste lands asynchronously; Return goes after it.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                session.send("\r")
            }
            watchAgentFiles(current) { [weak session] in session?.isRunning == true }
            terminals.select(session)
            record(audit, product: current, detail: "into=running")
            return show(done)
        }
        startSetupAgent(current, checkout: checkout, prompt: prompt, title: title, audit: audit)
    }

    /// Mark Done also moves the plan's open items to Done; Mark Open leaves them as they are.
    func setPlanDone(_ plan: FeaturePlan, _ done: Bool, in product: Product) {
        let linked = Set(plan.linkedIssueIDs)
        let summary = "Done with the plan \u{201C}\(plan.name)\u{201D}."
        update(product.id) { product in
            guard done else { return }
            for index in (product.issues ?? []).indices where linked.contains(product.issues![index].id) && !product.issues![index].isDone {
                product.issues![index].isDone = true
                product.issues![index].doneAt = .now
                product.issues![index].doneBy = nil
                product.issues![index].doneSummary = summary
            }
        }
        updatePlan(plan.id, in: product.id) {
            if done {
                $0.phase = .done
                $0.doneAt = .now
                for index in $0.steps.indices { $0.steps[index].personCheck = nil }
            } else {
                $0.phase = $0.executedAt == nil ? ($0.steps.isEmpty ? .planning : .ready) : .executing
                $0.doneAt = nil
                $0.requestedAt = .now
            }
        }
        record(done ? "plan.done" : "plan.reopen", product: product)
    }

    /// Removes it from this Mac. Work the agent already did stays in the code.
    func deletePlan(_ plan: FeaturePlan, from product: Product) {
        update(product.id) { $0.plans?.removeAll { $0.id == plan.id } }
        record("plan.delete", product: product)
        if case .plan(_, let open) = sheet, open == plan.id { sheet = nil }
        show("Deleted the plan \u{201C}\(plan.name)\u{201D}.")
    }

    func phaseText(_ plan: FeaturePlan, in product: Product? = nil) -> String {
        let agent = AgentCatalog.name(plan.startedWith ?? portfolio.agentProgram(for: product))
        switch plan.phase {
        case .planning where plan.waitingForSkills == true: return "waiting for you to pick skills"
        case .planning: return plan.revisions == nil ? "waiting for \(agent)'s plan" : "waiting for \(agent)'s revision"
        case .ready: return "ready to review"
        case .executing:
            let waiting = plan.chosenSteps.filter(\.needsCheck).count
            return "\(plan.progress.done) of \(plan.progress.total) steps done" + (waiting == 0 ? "" : ", \(waiting) to check")
        case .done: return "done"
        }
    }
}

/// The plans section of the Issues tab: open plans in the Open list, finished ones in the Done list.
struct PlanRows: View {
    /// `list`: one row per plan. `active`: a running plan as the main thing on the page, with what its agent is doing
    /// now, the auto-continue switch next to the plan's main control, its terminal's last lines, and every task.
    enum Style { case list, active }

    @Environment(AppModel.self) private var model
    let product: Product
    let plans: [FeaturePlan]
    var style: Style = .list
    /// The heading above the rows; nil for none.
    var title: String? = "Plans"
    @State private var collapsed: Set<UUID> = []
    /// The task whose failed check the person is describing.
    @State private var failing: String?
    @State private var failNote = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: Space.sm) {
                    Text(title).kitType(.labelMedium, Ink.text2)
                    Text("\(plans.count)").kitType(.meta, Ink.text3)
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hairlineAbove()
            }
            ForEach(plans) { row($0) }
        }
    }

    private func nowLine(_ plan: FeaturePlan) -> (text: String, tone: Tone) { model.planNowLine(plan) }

    /// The last few lines the running task's terminal printed, so the page shows the work without opening it.
    @ViewBuilder private func terminalTail(_ plan: FeaturePlan) -> some View {
        if let running = model.runningTask(plan) {
            let lines = TerminalLog.clean(running.session.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(4)
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).kitType(.monoSmall, Ink.text2).lineLimit(1).truncationMode(.tail)
                    }
                    Button("Open Terminal") {
                        model.terminals.select(running.session)
                        model.terminals.isVisible = true
                    }
                    .buttonStyle(.kit(.link))
                }
                .padding(Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Ink.panel2, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Latest output of task \(running.run.stepID)")
            }
        }
    }

    private func row(_ plan: FeaturePlan) -> some View {
        let problems = FeaturePlans.problems(model.planFiles[product.id] ?? [], for: plan)
        return HStack(alignment: .top, spacing: Space.md) {
            Icon(plan.phase == .done ? .check : .checklist, size: 13).foregroundStyle(plan.phase == .done ? Ink.ok : Ink.accent)
                .frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(plan.name).kitType(.labelMedium, plan.phase == .done ? Ink.text3 : Ink.text).fixedSize(horizontal: false, vertical: true)
                    if let audit = plan.audit.flatMap(PlanReviewFocus.init(rawValue:)) { TagBadge(AuditPlans.title(audit)) }
                }
                if style == .active, plan.phase == .executing {
                    let now = nowLine(plan)
                    Text(now.text).kitType(.label, Ink.tone(now.tone)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else {
                    if let summary = plan.summary, plan.phase != .planning { Text(summary).kitType(.meta, Ink.text2).lineLimit(2) }
                    Text(meta(plan)).kitType(.meta, Ink.text3)
                }
                if !problems.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("The plan file has a problem: \(problems[0])")
                            .kitType(.meta, Ink.warn).fixedSize(horizontal: false, vertical: true)
                        Button("Send to Agent") { model.askAgentToFixPlan(plan, in: product, problems: problems) }
                            .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                            .help("Types the problem into the planning agent's terminal so it fixes the plan file")
                    }
                }
                if plan.phase == .executing, let problem = model.checkpointProblem(plan, in: product) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("Task \(problem.task) reported, but its checkpoint can't be read: \(problem.problem)")
                            .kitType(.meta, Ink.warn).fixedSize(horizontal: false, vertical: true)
                        Button("Send to Agent") { model.askAgentToFixCheckpoint(plan, in: product, problem: problem) }
                            .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                            .help("Types the problem into the task's terminal so the agent rewrites its checkpoint")
                    }
                }
                if style == .active, plan.phase == .executing { terminalTail(plan).padding(.top, Space.xs) }
                if plan.phase == .executing { tasks(plan) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if plan.phase != .planning { model.sheet = .plan(productID: product.id, planID: plan.id) } }
            if style == .active, plan.phase == .executing {
                Toggle("Auto-continue", isOn: Binding(get: { plan.autoContinue == true },
                                                      set: { model.setAutoContinue(plan, $0, in: product) }))
                    .toggleStyle(.switch).controlSize(.small).kitType(.label, Ink.text2).fixedSize()
                    .disabled(product.isDemo)
                    .help("When a task reports completed, start the next one in a fresh session without asking. Goes on past a task that only needs your check. Stops at a blocked or unreadable checkpoint.")
            }
            phaseControl(plan)
            Menu {
                if plan.phase != .planning { Button("Open") { model.sheet = .plan(productID: product.id, planID: plan.id) } }
                if plan.phase == .executing {
                    Button("Send Next Task to Open Terminal") { model.startNextPlanTask(plan, in: product, inOpenTerminal: true) }
                        .disabled(!model.hasOpenAgentTerminal(product))
                    AgentModelMenu(product: product, action: { program, chosen in model.startNextPlanTask(plan, in: product, program: program, model: chosen) }) {
                        Text("Start Next Task With")
                    }
                    .disabled(model.runningTask(plan) != nil)
                }
                if OverseerQueue.isQueueable(plan) {
                    if model.isQueued(plan.id) {
                        Button("Remove from Queue") { model.unqueue(plan.id) }
                    } else {
                        Button("Add to Queue") { model.queuePlan(plan, in: product) }
                    }
                }
                if plan.phase == .ready || plan.phase == .executing {
                    Picker("When the Agent Runs Out", selection: Binding(get: { plan.onLimit ?? "" },
                                                                        set: { model.setPlanOnLimit(plan, $0.isEmpty ? nil : $0, in: product) })) {
                        Text("Default: \(model.overseerSettings.limitAction.title)").tag("")
                        ForEach(OverseerSettings.OnLimit.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Review Each Task with Another Agent", isOn: Binding(get: { plan.review ?? model.overseerSettings.reviewTasks },
                                                                                 set: { model.setPlanReview(plan, $0, in: product) }))
                }
                Button(plan.phase == .done ? "Mark Open" : "Mark Done") { model.setPlanDone(plan, plan.phase != .done, in: product) }
                Divider()
                Button("Delete", role: .destructive) { model.deletePlan(plan, from: product) }
            } label: { Icon(.more, size: 13) }
                .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                .disabled(product.isDemo)
                .help("More for this plan").accessibilityLabel("More for the plan \(plan.name)")
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .hairlineAbove()
    }

    @ViewBuilder private func phaseControl(_ plan: FeaturePlan) -> some View {
        switch plan.phase {
        case .planning where plan.waitingForSkills == true:
            Button("Start Planning") { model.startPlanning(plan, in: product) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .disabled(product.isDemo)
                .help("Closes the skills session and starts a fresh agent session for the plan, with the skills you installed")
        case .planning:
            HStack(spacing: Space.xs) {
                ProgressView().controlSize(.mini)
                Text("Planning").kitType(.label, Ink.text2)
            }
            .fixedSize()
            .help("The agent is reading the code and writing the plan. Answer its questions in its terminal.")
        case .ready:
            Button("Review Plan…") { model.sheet = .plan(productID: product.id, planID: plan.id) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .help("Tick the steps to do, add notes, then execute, revise, or discard it")
        case .executing where style == .active && model.runningTask(plan) != nil:
            EmptyView()
        case .executing:
            Button("Start Next Task") { model.startNextPlanTask(plan, in: product) }
                .buttonStyle(.kit(.secondary, compact: true))
                .disabled(product.isDemo)
                .help("Start a fresh agent session for the first unfinished task. Send to Open Terminal in the More menu types it into the agent already open.")
        case .done:
            EmptyView()
        }
    }

    /// The plan's tasks under its row, each with its status in words. The first one left to do is marked Next.
    @ViewBuilder private func tasks(_ plan: FeaturePlan) -> some View {
        let open = style == .active || !collapsed.contains(plan.id)
        let next = plan.chosenSteps.first { !$0.isDone }?.id
        VStack(alignment: .leading, spacing: Space.xs) {
            if style == .list { HStack(spacing: Space.lg) {
                Button {
                    if open { collapsed.insert(plan.id) } else { collapsed.remove(plan.id) }
                } label: {
                    HStack(spacing: Space.xs) {
                        Icon(open ? .chevronDown : .chevronRight, size: 9)
                        Text(open ? "Hide tasks" : "Show \(plan.steps.count) tasks")
                    }
                }
                .buttonStyle(.kit(.link))
                .accessibilityLabel(open ? "Hide the plan's tasks" : "Show the plan's \(plan.steps.count) tasks")
                Toggle("Continue automatically", isOn: Binding(get: { plan.autoContinue == true },
                                                               set: { model.setAutoContinue(plan, $0, in: product) }))
                    .toggleStyle(.checkbox).kitType(.meta, Ink.text2).disabled(product.isDemo)
                    .help("When a task reports completed, close its terminal and start the next task in a fresh session. A task paused with its context nearly full starts again in a fresh session. Goes on past a task that only needs your check. Stops at a blocked or unreadable checkpoint.")
            } }
            yourChecks(plan)
            if open {
                ForEach(plan.steps) { step in
                    let status = taskStatus(step, in: plan, next: next)
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Group {
                            if step.isDone, !step.needsCheck { Icon(.check, size: 10, weight: .bold).foregroundStyle(Ink.ok) }
                            else if step.isSkipped { Icon(.xmark, size: 9).foregroundStyle(Ink.text3) }
                            else { Circle().strokeBorder(Ink.tone(status.tone), lineWidth: 1).frame(width: 8, height: 8) } // grid: ok pending dot
                        }
                        .frame(width: 12)
                        Text("\(plan.number(of: step))").kitType(.monoSmall, Ink.text3).help("Task \(step.id)")
                        Text(step.shownTitle).kitType(.label, step.isSkipped || step.isDone ? Ink.text3 : Ink.text)
                            .strikethrough(step.isSkipped, color: Ink.text3).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Space.sm)
                        if step.id == next, !step.isDone, let agent = step.agent {
                            Text(AgentCatalog.name(agent)).kitType(.meta, Ink.text3).lineLimit(1).fixedSize()
                        }
                        if step.isDone, !step.needsCheck, let gate = step.gate, gate.allPassed, let line = gate.line {
                            HStack(spacing: Space.xs) {
                                Icon(.check, size: 9)
                                Text("Checked")
                            }
                            .kitType(.meta, Ink.text3).fixedSize()
                            .help(line)
                            .accessibilityLabel("Checked: \(line)")
                        }
                        let paused = step.id == next && !step.isDone && model.isTaskPaused(plan)
                        Text(paused ? "Paused by you" : status.words)
                            .kitType(.meta, paused ? Ink.text2 : Ink.tone(status.tone)).lineLimit(1).fixedSize()
                        if step.id == next, step.gate?.verify == .failed, !step.isDone {
                            Button("Send Back") { model.sendBackFailedCheck(plan, step: step, in: product) }
                                .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                .help("Start task \(step.id) again with the failed check's output, so its agent fixes the cause")
                        }
                        if step.isDone, step.gate?.review != .running, model.reviewableReport(plan, step: step, in: product) != nil {
                            Button(step.gate?.review == nil ? "Review" : "Review Again") { model.reviewTask(plan, step: step, in: product) }
                                .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                .help("Have another agent review task \(step.id)'s changes. Important findings become a step right after it.")
                        }
                        if step.id == next, status.words == "Next" {
                            Button("Start") { model.startNextPlanTask(plan, in: product) }
                                .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                .help("Start a fresh agent session for task \(step.id)")
                        } else if step.id == next {
                            if model.runningTask(plan) != nil {
                                if paused {
                                    Button("Resume") { model.resumeTask(plan, in: product) }
                                        .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                        .help("Tell task \(step.id)'s agent to carry on where it stopped, in the same session")
                                } else {
                                    Button("Pause") { model.pauseTask(plan, in: product) }
                                        .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                        .help("Stop task \(step.id)'s agent where it is, as Esc does in its terminal. Its session stays open; Resume carries on.")
                                }
                            }
                            Button("Restart") { model.restartPlanTask(plan, in: product) }
                                .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                .help("Close task \(step.id)'s terminal and pick the task up again in a fresh session, from its checkpoint. Use it when the agent's context is full.")
                            Button("Mark Done") { model.markTaskDone(plan, step: step, in: product) }
                                .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                                .help("You checked task \(step.id) yourself: count it as done and go on to the next task")
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .help(status.help ?? step.shownTitle)
                    if let line = overseerLine(step) {
                        Text(line).kitType(.meta, Ink.text3).lineLimit(2).padding(.leading, Space.xl)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.top, Space.xs)
    }

    /// What the plan left for the person: one row per check, with the tasks it settles and exactly what to do.
    @ViewBuilder private func yourChecks(_ plan: FeaturePlan) -> some View {
        ForEach(plan.checkGroups, id: \.steps.first?.id) { group in
            if let step = group.steps.last {
                let numbers = group.steps.map { "\(plan.number(of: $0))" }.joined(separator: ", ")
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("Needs your check: \(group.steps.count == 1 ? "task" : "tasks") \(numbers)").kitType(.labelMedium, Ink.warn)
                        Spacer(minLength: Space.sm)
                        Button("It Passed") { model.markTaskDone(plan, step: step, in: product) }
                            .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                            .help(group.steps.count == 1 ? "You checked it: count task \(numbers) as done" : "You checked it: count tasks \(numbers) as done. They wait on the same check.")
                        Button("It Failed") { failing = failing == step.id ? nil : step.id; failNote = "" }
                            .buttonStyle(.kit(.link)).disabled(product.isDemo).fixedSize()
                            .help("Say what you saw. A step to fix it runs before the later tasks.")
                    }
                    Text(group.check.action).kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if failing == step.id {
                        HStack(spacing: Space.sm) {
                            KitField(placeholder: "What went wrong, or the failing lines", text: $failNote)
                            Button("Cancel") { failing = nil }.buttonStyle(.kit(.ghost, compact: true))
                            Button("Add Fix Step") {
                                model.failTaskCheck(plan, step: step, note: failNote, in: product)
                                failing = nil
                            }
                            .buttonStyle(.kit(.secondary, compact: true))
                        }
                    }
                }
                .padding(Space.sm).frame(maxWidth: .infinity, alignment: .leading)
                .background(Ink.warn.soft(0.08), in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// The task's check and review, else the overseer's latest note on it. Checks that all passed show as a mark
    /// in the row instead, so a finished plan reads as one line per task.
    private func overseerLine(_ step: FeaturePlan.Step) -> String? {
        if step.isDone, step.gate?.allPassed == true { return nil }
        if let gate = step.gate?.line { return gate }
        if step.reviewOf != nil, !step.isDone { return "Added by the review of task \(step.reviewOf ?? "")" }
        if let task = step.checkOf, !step.isDone { return "Added because your check of task \(task) failed" }
        guard !step.isDone, let last = step.overseerNotes?.last else { return nil }
        if let until = step.waitUntil { return "Waiting for the usage reset, \(RelativeTime.short(until, now: model.now))" }
        return last
    }

    private func taskStatus(_ step: FeaturePlan.Step, in plan: FeaturePlan, next: String?) -> (words: String, tone: Tone, help: String?) {
        model.taskStatus(step, in: plan, product: product, next: next)
    }

    private func meta(_ plan: FeaturePlan) -> String {
        let agent = AgentCatalog.name(plan.startedWith ?? model.portfolio.agentProgram(for: product))
        var parts: [String] = []
        switch plan.phase {
        case .planning where plan.waitingForSkills == true:
            parts.append("Pick skills first: install the ones you want above, then Start Planning")
        case .planning:
            parts.append((plan.revisions == nil ? "Asked \(agent) " : "Asked \(agent) to revise ")
                         + plan.requestedAt.formatted(.relative(presentation: .named)))
        case .ready:
            parts.append("Ready to review · \(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s")")
            if let questions = plan.questions, !questions.isEmpty { parts.append("\(questions.count) open question\(questions.count == 1 ? "" : "s")") }
        case .executing:
            parts.append("\(agent) is working · \(plan.progress.done) of \(plan.progress.total) steps done")
        case .done:
            parts.append("Done \((plan.doneAt ?? plan.createdAt).formatted(.relative(presentation: .named))) · \(plan.progress.total) steps")
        }
        if plan.linkedIssueIDs.count > 1 {
            parts.append("from \(plan.linkedIssueIDs.count) issues")
        } else if let issueID = plan.issueID, let issue = product.issues?.first(where: { $0.id == issueID }) {
            parts.append("from \u{201C}\(issue.title)\u{201D}")
        }
        return parts.joined(separator: " · ")
    }
}

/// The plan as a checklist. Ready: tick steps, add notes, execute, revise, or discard. Later: progress.
struct PlanSheet: View {
    @Environment(AppModel.self) private var model
    let productID: UUID
    let planID: UUID
    @State private var skipped: Set<String> = []
    @State private var notes: [String: String] = [:]
    @State private var noting: Set<String> = []
    /// Answers to the steps' questions, by `FeaturePlans.answerKey`. A missing or empty one keeps the prediction.
    @State private var answers: [String: String] = [:]
    /// Questions where the person is typing an answer of their own.
    @State private var writing: Set<String> = []
    @State private var note = ""
    @State private var loaded = false
    @State private var adding = false
    @State private var newTitle = ""
    @State private var newDetail = ""
    /// The step being rewritten in place, and its draft.
    @State private var editing: String?
    @State private var editTitle = ""
    @State private var editDetail = ""
    /// The reviews picked for Review Plan; nil means the last review's, or the product type's defaults.
    @State private var reviewFocuses: Set<PlanReviewFocus>?
    /// The agent picked to review; empty means another agent than the plan's own.
    @State private var reviewer = ""
    /// The auditor's model for this audit; "" for its usual one. Cleared when the auditor changes.
    @State private var reviewerModel = ""
    /// Installed agents, by program name; nil until looked up.
    @State private var agents: [String]? = nil

    var body: some View {
        let product = model.product(productID)
        let plan = model.plan(planID, in: productID)
        let agent = AgentCatalog.name(plan?.startedWith ?? model.portfolio.agentProgram(for: product))
        let reviewing = plan?.phase == .ready
        let chosen = (plan?.steps ?? []).filter { !skipped.contains($0.id) }.count
        SheetPanel(width: 720) {
            SheetHeader(icon: .checklist, title: plan?.name ?? "Plan", message: plan.map { message($0, agent: agent) })
            ScrollView {
                if let plan, let product {
                    content(plan, product: product, reviewing: reviewing)
                        .padding(.horizontal, Space.xl).padding(.bottom, Space.sm)
                } else {
                    EmptyState(icon: .checklist, title: "No plan", message: "It was deleted.", compact: true).padding(.horizontal, Space.xl)
                }
            }
            .frame(maxHeight: 600)
            .fixedSize(horizontal: false, vertical: true) // short plans don't leave an empty panel
            SheetFooter(note: reviewing ? (product?.isDemo == true ? "Demo plan. Nothing is sent." : "Unticked tasks are deferred.") : "") {
                if reviewing, let plan, let product {
                    Button("Discard Plan") { model.deletePlan(plan, from: product) }
                        .buttonStyle(.kit(.ghost)).disabled(product.isDemo)
                        .help("Delete this plan. Nothing in the code changes.")
                    Spacer(minLength: Space.sm)
                    Button("Revise") { model.revisePlan(plan.id, in: product, skipped: skipped, notes: notes, note: note, answers: answers) }
                        .buttonStyle(.kit(.secondary)).disabled(product.isDemo)
                        .help("Send your notes and unticked steps back to \(agent) for a new version")
                    Button("Approve & Start Next Task") {
                        model.executePlan(plan.id, in: product, skipped: skipped, notes: notes, note: note, answers: answers)
                    }
                    .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(product.isDemo || chosen == 0)
                    .help("Send the ticked steps, your notes, and your answers to \(agent). Questions you left keep \(agent)'s prediction.")
                } else if plan?.phase == .executing, let plan, let product {
                    Button("Close") { model.sheet = nil }.buttonStyle(.kit(.ghost))
                    Toggle("Continue automatically", isOn: Binding(get: { plan.autoContinue == true },
                                                                   set: { model.setAutoContinue(plan, $0, in: product) }))
                        .toggleStyle(.checkbox).kitType(.label, Ink.text2).disabled(product.isDemo)
                        .help("When a task reports completed, start the next one in a fresh session")
                    Spacer(minLength: Space.sm)
                    Button("Send to Open Terminal") {
                        model.sheet = nil
                        model.startNextPlanTask(plan, in: product, inOpenTerminal: true)
                    }
                    .buttonStyle(.kit(.secondary)).disabled(product.isDemo || !model.hasOpenAgentTerminal(product))
                    .help("Type the next task into the \(agent) terminal that is already open")
                    Button("Start Next Task") {
                        model.sheet = nil
                        model.startNextPlanTask(plan, in: product)
                    }
                    .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction).disabled(product.isDemo)
                    .help("Start a fresh \(agent) session for the first unfinished task")
                } else {
                    Button("Close") { model.sheet = nil }.buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
                }
            }
        }
        .onAppear {
            guard !loaded, let plan else { return }
            loaded = true
            skipped = Set(plan.steps.filter(\.isSkipped).map(\.id))
            notes = Dictionary(uniqueKeysWithValues: plan.steps.compactMap { step in step.note.map { (step.id, $0) } })
            noting = Set(notes.keys)
            for step in plan.steps {
                for (index, question) in (step.questions ?? []).enumerated() {
                    guard let answer = question.answer else { continue }
                    let key = FeaturePlans.answerKey(step: step.id, index: index)
                    answers[key] = answer
                    if !question.options.contains(answer) { writing.insert(key) }
                }
            }
        }
    }

    private func message(_ plan: FeaturePlan, agent: String) -> String {
        switch plan.phase {
        case .planning: "Waiting for \(agent) to write the plan."
        case .ready: FeaturePlans.questionCount(plan).asked > 0
            ? "\(agent)'s plan, with its predictions for the decisions each step makes on its own. Answer the ones you care about; the rest go ahead as predicted. Nothing changes until you approve."
            : "\(agent)'s plan. Nothing changes until you execute it. Untick steps you don't want; add a note to any step."
        case .executing: "\(agent) is working through it: \(plan.progress.done) of \(plan.progress.total) steps done."
        case .done: "Done \((plan.doneAt ?? plan.createdAt).formatted(.relative(presentation: .named)))."
        }
    }

    @ViewBuilder private func content(_ plan: FeaturePlan, product: Product, reviewing: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            HStack(spacing: Space.sm) {
                TagBadge(phaseLabel(plan), tone: plan.phase == .done ? .ok : .accent)
                if product.isDemo { DemoBadge() }
                if plan.linkedIssueIDs.count > 1 {
                    let titles = plan.linkedIssueIDs.compactMap { id in product.issues?.first { $0.id == id }?.title }
                    Text("From \(plan.linkedIssueIDs.count) issues: " + titles.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", "))
                        .kitType(.meta, Ink.text3).lineLimit(2).help(titles.joined(separator: "\n"))
                } else if let issueID = plan.issueID, let issue = product.issues?.first(where: { $0.id == issueID }) {
                    Text("From the issue \u{201C}\(issue.title)\u{201D}").kitType(.meta, Ink.text3).lineLimit(1)
                }
            }
            if let summary = plan.summary { Text(summary).kitType(.body, Ink.text).fixedSize(horizontal: false, vertical: true) }
            // While reviewing, the plan review comes before the steps: it is what to settle before approving.
            let critiqueFirst = reviewing
            if critiqueFirst { critiqueSection(plan, product: product, reviewing: reviewing) }
            group(reviewing ? "Steps · \(plan.steps.count - skipped.count) of \(plan.steps.count) ticked" + questionsLabel(plan) : "Steps") {
                VStack(spacing: 0) {
                    ForEach(plan.steps) { step in
                        stepRow(step, reviewing: reviewing, disabled: product.isDemo, plan: plan, product: product)
                    }
                }
                .background(Ink.panel, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
                if plan.phase != .planning { addStep(plan, product: product) }
            }
            if let questions = plan.questions, !questions.isEmpty { list("Open questions", questions) }
            if let risks = plan.risks, !risks.isEmpty { list("Risks", risks) }
            if !critiqueFirst, plan.critique != nil || reviewing { critiqueSection(plan, product: product, reviewing: reviewing) }
            if reviewing {
                group("Note for the agent") {
                    KitField(placeholder: "Optional. Sent with Execute or Revise.", text: $note).disabled(product.isDemo)
                }
            }
        }
    }

    /// Review Plan: another agent reviews the plan for the chosen reviews (UI/UX, gameplay, security, best practices) and
    /// suggests edits. Each suggestion can become a step or a note; nothing is added on its own.
    @ViewBuilder private func critiqueSection(_ plan: FeaturePlan, product: Product, reviewing: Bool) -> some View {
        let critique = plan.critique
        let kind = critique?.kind ?? product.kind
        let picked = reviewFocuses ?? Set(critique?.focusList ?? PlanReviewFocus.defaults(for: kind))
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Text("Plan audit").kitType(.section).accessibilityAddTraits(.isHeader)
                if let critique { ForEach(critique.focusList) { TagBadge($0.title) } }
                Spacer()
                if critique?.status == .running, let critique {
                    if model.critiqueSession(for: plan.id) != nil {
                        Button("Show Terminal") { model.showCritique(plan) }
                            .buttonStyle(.kit(.ghost, compact: true))
                            .help("See what \(AgentCatalog.name(critique.critic)) is doing in its terminal")
                    }
                    Button("Stop") { model.stopCritique(plan, in: product) }
                        .buttonStyle(.kit(.secondary, compact: true)).disabled(product.isDemo)
                        .help("Stop the audit and close its terminal. The plan is not changed.")
                }
            }
            if reviewing, critique?.status != .running {
                reviewPicker(plan, product: product, kind: kind, picked: picked, again: critique != nil)
            }
            if let critique {
                HStack(spacing: Space.sm) {
                    if critique.status == .running { ProgressView().controlSize(.mini) }
                    Text(critique.line).kitType(.meta, critique.status == .skipped ? Ink.text3 : Ink.text2)
                    if critique.status == .running {
                        Text("· started \(RelativeTime.short(critique.started, now: model.now)), usually a few minutes")
                            .kitType(.meta, Ink.text3)
                    }
                }
                if critique.status == .running {
                    Text("It reads the plan and the code in a terminal of its own, then lists suggested edits here. Nothing in the plan changes until you accept one.")
                        .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                }
                if let summary = critique.summary, critique.status == .done {
                    Text(summary).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                }
                let findings = critique.findings ?? []
                let acceptable = findings.indices.filter { findings[$0].used != true && (findings[$0].change != .note || reviewing) }
                if acceptable.count > 1, reviewing || plan.phase == .executing {
                    HStack(spacing: Space.sm) {
                        Text("Accept each change you agree with; \(Brand.name) makes it to the plan. Nothing changes until you do.")
                            .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Accept All") { acceptAll(acceptable, findings: findings, critic: critique.critic, plan: plan, product: product) }
                            .buttonStyle(.kit(.ghost, compact: true)).disabled(product.isDemo)
                            .help("Make all \(acceptable.count) changes, in the order listed")
                    }
                }
                if !findings.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(findings.enumerated()), id: \.offset) { index, finding in
                            critiqueRow(finding, index: index, critic: critique.critic, plan: plan, product: product, reviewing: reviewing,
                                        showFocus: critique.focusList.count > 1)
                        }
                    }
                    .background(Ink.panel, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
                }
            } else if !reviewing {
                Text("Not audited.").kitType(.meta, Ink.text3)
            }
        }
        .task { if agents == nil { agents = await Task.detached { AgentCatalog.installed().map(\.program) }.value } }
    }

    /// The audits to run, the agent that runs them, and Audit Plan.
    private func reviewPicker(_ plan: FeaturePlan, product: Product, kind: ProductKind, picked: Set<PlanReviewFocus>, again: Bool) -> some View {
        let author = plan.startedWith ?? model.portfolio.agentProgram(for: product)
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text("Have another agent audit the plan before you approve it. Pick what it looks at. It proposes new steps, edits, and removals; the plan changes only for the ones you accept.")
                .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.xs) {
                Text("Audit for").kitType(.label, Ink.text2)
                ForEach(PlanReviewFocus.allCases) { focus in
                    FilterChip(label: focus.title, selected: picked.contains(focus)) {
                        var next = picked
                        if next.contains(focus) { next.remove(focus) } else { next.insert(focus) }
                        reviewFocuses = next
                    }
                    .help(focus.help(kind))
                    .accessibilityAddTraits(picked.contains(focus) ? .isSelected : [])
                }
            }
            HStack(spacing: Space.sm) {
                Text("Auditor").kitType(.label, Ink.text2)
                let installed = agents.map(Set.init)
                let automatic = installed.flatMap { model.auditor(for: plan, in: product, installed: $0) }
                Picker("Auditor", selection: $reviewer) {
                    Text(automatic.map { "Automatic: \(AgentCatalog.name($0))" + ($0 == author ? "" : " (not \(AgentCatalog.name(author)))") }
                         ?? "Automatic: another agent than \(AgentCatalog.name(author))").tag("")
                    Divider()
                    ForEach(AgentCatalog.all) { spec in
                        let isInstalled = installed?.contains(spec.program) ?? true
                        Text(spec.program == author ? "\(spec.name) (wrote the plan)" : isInstalled ? spec.name : "\(spec.name) (not installed)")
                            .tag(spec.program)
                            .selectionDisabled(!isInstalled)
                    }
                }
                .labelsHidden().fixedSize()
                .accessibilityLabel("Auditor")
                .onChange(of: reviewer) { reviewerModel = "" }
                .help("The agent that audits the plan. Automatic picks another agent than the one that wrote it, with usage left.")
                if !reviewer.isEmpty {
                    AgentModelPicker(agent: reviewer, current: reviewerModel, set: { reviewerModel = $0 },
                                     defaultLabel: model.portfolio.agentModel(for: product, program: reviewer).map { "Usual (\($0))" } ?? "Agent default",
                                     labeled: false)
                        .help("The model the auditor starts with, for this audit only")
                }
                Button(again ? "Audit Again" : "Audit Plan") {
                    let order = PlanReviewFocus.allCases.filter { picked.contains($0) }
                    model.startCritique(plan, in: product, focuses: order, critic: reviewer.isEmpty ? nil : reviewer,
                                        criticModel: reviewerModel.isEmpty ? nil : reviewerModel)
                }
                .buttonStyle(.kit(.secondary, compact: true)).disabled(product.isDemo || picked.isEmpty)
                .help(picked.isEmpty ? "Pick at least one audit" : "Audit the plan for \(PlanReviewFocus.names(PlanReviewFocus.allCases.filter { picked.contains($0) }))")
                Spacer(minLength: 0)
            }
        }
    }

    private func acceptAll(_ indices: [Int], findings: [PlanCritique.Finding], critic: String, plan: FeaturePlan, product: Product) {
        for index in indices {
            if findings[index].change == .note {
                addToNote(findings[index], critic: critic)
                model.markCritique(plan, finding: index, in: product, audit: "note")
            } else if !model.acceptCritique(plan, finding: index, in: product) {
                return
            }
        }
    }

    /// What accepting a finding does, in words: "New step, after step 2", "Edit step 3".
    private func changeLabel(_ finding: PlanCritique.Finding, plan: FeaturePlan) -> String {
        switch finding.change {
        case .add: "New step, " + PlanCritiques.placement(finding, in: plan)
        case .edit: "Edit step \(finding.step ?? "")"
        case .remove: "Remove step \(finding.step ?? "")"
        case .note: finding.step.map { "Note on step \($0)" } ?? "Note for the plan"
        }
    }

    private func critiqueRow(_ finding: PlanCritique.Finding, index: Int, critic: String, plan: FeaturePlan, product: Product, reviewing: Bool,
                             showFocus: Bool) -> some View {
        let used = finding.used == true
        let target = finding.step.flatMap { id in plan.steps.first { $0.id == id } }
        return HStack(alignment: .top, spacing: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    StatusPill(finding.isImportant ? "Important" : "Minor", tone: finding.isImportant ? .warn : .muted)
                    if showFocus, let focus = finding.reviewFocus { TagBadge(focus.title) }
                    Text(finding.title).kitType(.labelMedium, used ? Ink.text3 : Ink.text).fixedSize(horizontal: false, vertical: true)
                }
                Text(finding.detail).kitType(.meta, used ? Ink.text3 : Ink.text2).fixedSize(horizontal: false, vertical: true)
                // The change itself, as it would stand in the plan.
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(changeLabel(finding, plan: plan)).kitType(.monoSmall, Ink.text3)
                    switch finding.change {
                    case .add, .edit:
                        Text(finding.change == .edit ? (finding.newTitle ?? target?.title ?? finding.title) : finding.stepTitle)
                            .kitType(.label, used ? Ink.text3 : Ink.text).fixedSize(horizontal: false, vertical: true)
                        if finding.change == .add || finding.newDetail != nil {
                            Text(finding.stepDetail).kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                        }
                    case .remove:
                        if let target { Text(target.title).kitType(.label, Ink.text3).strikethrough(!used) }
                    case .note:
                        EmptyView()
                    }
                }
                .padding(.leading, Space.sm)
                .overlay(alignment: .leading) { Rectangle().fill(Ink.line).frame(width: Metric.hairline * 2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if used {
                Text("Used").kitType(.meta, Ink.text3)
            } else if reviewing || plan.phase == .executing {
                switch finding.change {
                case .note:
                    if reviewing {
                        Button("Add to Note") { addToNote(finding, critic: critic); model.markCritique(plan, finding: index, in: product, audit: "note") }
                            .buttonStyle(.kit(.secondary, compact: true)).disabled(product.isDemo)
                            .help(finding.step.map { "Add it to step \($0)'s note, sent with Approve or Revise" } ?? "Add it to the note for the agent, sent with Approve or Revise")
                    }
                case .add, .edit, .remove:
                    Button(finding.change == .add ? "Add Step" : finding.change == .edit ? "Apply Edit" : "Remove Step") {
                        model.acceptCritique(plan, finding: index, in: product)
                    }
                    .buttonStyle(.kit(.secondary, compact: true))
                    .disabled(product.isDemo || (finding.change == .add && plan.steps.count >= FeaturePlans.maxSteps) || (finding.change != .add && target == nil))
                    .help(finding.change == .add ? "Add the step \(PlanCritiques.placement(finding, in: plan))"
                          : target == nil ? "That step is no longer in the plan"
                          : finding.change == .edit ? "Replace step \(target!.id) with this" : "Take step \(target!.id) out of the plan")
                }
                IconButton(.xmark, label: "Set aside \u{201C}\(finding.title)\u{201D}") { model.markCritique(plan, finding: index, in: product, audit: "dismiss") }
                    .disabled(product.isDemo)
            }
        }
        .padding(Space.md)
        .hairlineAbove()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(finding.isImportant ? "Important" : "Minor"): \(finding.title). \(changeLabel(finding, plan: plan))")
    }

    private func addToNote(_ finding: PlanCritique.Finding, critic: String) {
        let line = PlanCritiques.note(finding, critic: critic)
        if let step = finding.step {
            let current = (notes[step] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            notes[step] = current.isEmpty ? line : current + " " + line
            noting.insert(step)
        } else {
            let current = note.trimmingCharacters(in: .whitespacesAndNewlines)
            note = current.isEmpty ? line : current + " " + line
        }
    }

    /// " · 2 of 5 predictions changed", or nothing when the plan asks no questions.
    private func questionsLabel(_ plan: FeaturePlan) -> String {
        let keys = plan.steps.flatMap { step in (step.questions ?? []).indices.map { (FeaturePlans.answerKey(step: step.id, index: $0), step.questions![$0]) } }
        guard !keys.isEmpty else { return "" }
        let changed = keys.filter { key, question in
            let answer = (answers[key] ?? "").trimmingCharacters(in: .whitespaces)
            return !answer.isEmpty && answer.caseInsensitiveCompare(question.prediction) != .orderedSame
        }.count
        return " · \(changed) of \(AppModel.count(keys.count, "prediction")) changed"
    }

    /// One decision the step makes on its own: the question, the agent's prediction (picked unless changed), other
    /// choices, and an answer of the person's own. Read-only once the plan runs.
    private func questionRow(_ question: FeaturePlan.Question, key: String, reviewing: Bool, disabled: Bool) -> some View {
        let answer = (answers[key] ?? "").trimmingCharacters(in: .whitespaces)
        let picked = answer.isEmpty ? question.prediction : answer
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Icon(.question, size: 11).foregroundStyle(Ink.accent)
                Text(question.question).kitType(.label, Ink.text).fixedSize(horizontal: false, vertical: true)
            }
            if reviewing {
                FlowLayout(spacing: Space.xs) {
                    ForEach(question.options, id: \.self) { option in
                        let short = option.count > 60 ? String(option.prefix(59)) + "…" : option
                        FilterChip(label: option == question.prediction ? "\(short) · predicted" : short,
                                   selected: !writing.contains(key) && picked.caseInsensitiveCompare(option) == .orderedSame) {
                            writing.remove(key)
                            answers[key] = option == question.prediction ? nil : option
                        }
                        .disabled(disabled)
                        .help((option == question.prediction ? "What the agent does if you leave it: " : "Choose instead of the prediction: ") + option)
                    }
                    FilterChip(label: "Other…", selected: writing.contains(key)) { writing.insert(key) }
                        .disabled(disabled).help("Write your own answer")
                }
                if writing.contains(key) {
                    KitField(placeholder: "Your answer. Empty keeps the prediction.", text: Binding(get: { answers[key] ?? "" }, set: { answers[key] = $0 }))
                        .disabled(disabled)
                }
            } else {
                Text(question.isAnswered ? "You decided: \(question.outcome)" : "Predicted: \(question.outcome)")
                    .kitType(.meta, question.isAnswered ? Ink.text2 : Ink.text3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.sm).frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.accent.soft(0.05), in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Question: \(question.question). Predicted: \(question.prediction)")
    }

    private func phaseLabel(_ plan: FeaturePlan) -> String {
        switch plan.phase {
        case .planning: "Planning"
        case .ready: "Ready to review"
        case .executing: "Executing"
        case .done: "Done"
        }
    }

    /// Add Step: the person writes a step of their own. It goes at the end; Move Up places it.
    @ViewBuilder private func addStep(_ plan: FeaturePlan, product: Product) -> some View {
        if adding {
            VStack(alignment: .leading, spacing: Space.sm) {
                KitField(placeholder: "What this step does", text: $newTitle).disabled(product.isDemo)
                KitField(placeholder: "Optional. Scope and how to check it's done", text: $newDetail).disabled(product.isDemo)
                HStack(spacing: Space.sm) {
                    Spacer()
                    Button("Cancel") { adding = false; newTitle = ""; newDetail = "" }.buttonStyle(.kit(.ghost))
                    Button("Add Step") {
                        if model.addPlanStep(plan, title: newTitle, detail: newDetail, in: product) {
                            newTitle = ""; newDetail = ""; adding = false
                        }
                    }
                    .buttonStyle(.kit(.secondary))
                    .disabled(product.isDemo || newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } else {
            Button { adding = true } label: {
                HStack(spacing: Space.xs) { Icon(.plus, size: 10); Text("Add Step") }
            }
            .buttonStyle(.kit(.link)).disabled(product.isDemo || plan.steps.count >= FeaturePlans.maxSteps)
            .help(plan.phase == .ready ? "Add a step of your own to the plan"
                  : plan.phase == .done ? "Add a step to the finished plan. It opens again, with the new step still to do."
                  : "Add a step to the running plan. Tasks run in list order.")
        }
    }

    private func stepRow(_ step: FeaturePlan.Step, reviewing: Bool, disabled: Bool, plan: FeaturePlan, product: Product) -> some View {
        let isSkipped = reviewing ? skipped.contains(step.id) : step.isSkipped
        return HStack(alignment: .top, spacing: Space.md) {
            if reviewing {
                Toggle(isOn: Binding(get: { !skipped.contains(step.id) },
                                     set: { on in if on { skipped.remove(step.id) } else { skipped.insert(step.id) } })) { EmptyView() }
                    .toggleStyle(.checkbox).labelsHidden().disabled(disabled)
                    .accessibilityLabel("Do step \(plan.number(of: step)): \(step.shownTitle)")
                    .help(isSkipped ? "Deferred from this execution." : "Included")
            } else {
                Group {
                    if step.isDone { Icon(.check, size: 11, weight: .bold).foregroundStyle(Ink.ok) }
                    else if step.isSkipped { Icon(.xmark, size: 10).foregroundStyle(Ink.text3) }
                    else { Circle().strokeBorder(Ink.text3, lineWidth: 1).frame(width: 10, height: 10) } // grid: ok pending dot
                }
                .frame(width: 14, height: 14).padding(.top, 2)
                .accessibilityLabel(step.isDone ? "Done" : step.isSkipped ? "Left out" : "Not done yet")
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text("\(plan.number(of: step))").kitType(.monoSmall, Ink.text3).help("Task \(step.id)")
                    Text(step.shownTitle).kitType(.labelMedium, isSkipped ? Ink.text3 : Ink.text).strikethrough(isSkipped, color: Ink.text3)
                        .fixedSize(horizontal: false, vertical: true)
                    if step.optional == true { TagBadge("Optional") }
                    if step.added == true { TagBadge("Added by you") }
                    if let task = step.addedByTask { TagBadge("Added by task \(task)", tone: .accent) }
                    else if let task = step.editedByTask, step.editedByPerson != true { TagBadge("Changed by task \(task)", tone: .accent) }
                }
                if editing == step.id {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        KitField(placeholder: "What this step does", text: $editTitle)
                        KitField(placeholder: "Scope and how to check it's done", text: $editDetail)
                        HStack(spacing: Space.sm) {
                            Spacer()
                            Button("Cancel") { editing = nil }.buttonStyle(.kit(.ghost))
                            Button("Save Step") {
                                if model.editPlanStep(plan, step: step.id, title: editTitle, detail: editDetail, in: product) { editing = nil }
                            }
                            .buttonStyle(.kit(.secondary))
                            .disabled(editTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                if let report = model.planCheckpoints[productID]?.last(where: { $0.checkpoint.plan == planID && $0.checkpoint.task == step.id }) {
                    Text("Agent reported: \(report.checkpoint.status.rawValue)").kitType(.meta, Ink.text2)
                    Text(report.checkpoint.summary).kitType(.meta, Ink.text2)
                    if !report.checkpoint.blockers.isEmpty {
                        Text("Blocked: " + report.checkpoint.blockers.joined(separator: "; ")).kitType(.meta, Ink.text2)
                    }
                    if !report.checkpoint.checks.isEmpty {
                        Text("Checks: " + report.checkpoint.checks.joined(separator: "; ")).kitType(.meta, Ink.text2)
                    }
                    if !report.checkpoint.unverified.isEmpty {
                        Text("Unverified: " + report.checkpoint.unverified.joined(separator: "; ")).kitType(.meta, Ink.text2)
                    }
                    if !report.checkpoint.nextAction.isEmpty {
                        Text("Next: " + report.checkpoint.nextAction).kitType(.meta, Ink.text2)
                    }
                }
                if let summary = step.summary { Text(summary).kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true) }
                else if let detail = step.detail { Text(detail).kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true) }
                if let files = step.files, !files.isEmpty {
                    Text(files.joined(separator: "  ")).kitType(.monoSmall, Ink.text3).lineLimit(2)
                }
                if !isSkipped || !reviewing, let questions = step.questions, !questions.isEmpty {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                        questionRow(question, key: FeaturePlans.answerKey(step: step.id, index: index), reviewing: reviewing, disabled: disabled)
                    }
                }
                if reviewing, noting.contains(step.id) {
                    KitField(placeholder: "Note for this step", text: Binding(get: { notes[step.id] ?? "" }, set: { notes[step.id] = $0 }))
                        .disabled(disabled)
                } else if !reviewing, let note = step.note {
                    Text("Your note: \(note)").kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if reviewing, !noting.contains(step.id) {
                Button("Note") { noting.insert(step.id) }
                    .buttonStyle(.kit(.link)).disabled(disabled)
                    .help("Add a note the agent gets with this step")
            }
            if (plan.phase == .ready || plan.phase == .executing), !step.isDone {
                let index = plan.steps.firstIndex { $0.id == step.id } ?? 0
                Menu {
                    Button("Edit Step…") { editTitle = step.title; editDetail = step.detail ?? ""; editing = step.id }
                    Divider()
                    Button("Move Up") { model.movePlanStep(plan, step: step.id, by: -1, in: product) }.disabled(index == 0)
                    Button("Move Down") { model.movePlanStep(plan, step: step.id, by: 1, in: product) }.disabled(index == plan.steps.count - 1)
                    Divider()
                    Button("Remove Step", role: .destructive) {
                        skipped.remove(step.id); notes[step.id] = nil; noting.remove(step.id)
                        model.removePlanStep(plan, step: step.id, in: product)
                    }
                    .disabled(plan.steps.count == 1)
                } label: { Icon(.more, size: 12) }
                    .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                    .disabled(disabled)
                    .help("Edit, move, or remove this step").accessibilityLabel("More for step \(plan.number(of: step)): \(step.shownTitle)")
            }
        }
        .padding(Space.md)
        .hairlineAbove()
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        group(title) {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text("• " + item).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(title).kitType(.section).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// Feature briefs have their own workspace instead of sharing the short issue composer. Next to a brief, the tab offers
/// audits as plans: a UI/UX review, a security audit, and for a game a gameplay review.
/// A new plan from a feature brief, an audit, or a plan imported from a web conversation. Shown in the New Plan sheet
/// from the Work tab, so the form is there when wanted and out of the way of the work in progress.
struct PlanComposer: View {
    @Environment(AppModel.self) private var model
    let product: Product
    /// Called once a plan was started or imported, to close the sheet.
    var onStart: () -> Void = {}

    private var brief: String { model.planBriefDrafts[product.id] ?? "" }
    private var briefBinding: Binding<String> {
        Binding(get: { model.planBriefDrafts[product.id] ?? "" }, set: { model.planBriefDrafts[product.id] = $0 })
    }
    private var importedPlan: String { model.planImportDrafts[product.id] ?? "" }
    private var importedPlanBinding: Binding<String> {
        Binding(get: { model.planImportDrafts[product.id] ?? "" }, set: { model.planImportDrafts[product.id] = $0 })
    }
    private var focus: String { model.planFocusDrafts[product.id] ?? "" }
    private var focusBinding: Binding<String> {
        Binding(get: { model.planFocusDrafts[product.id] ?? "" }, set: { model.planFocusDrafts[product.id] = $0 })
    }

    var body: some View {
        let agent = AgentCatalog.name(model.portfolio.agentProgram(for: product))
        let kind = product.kind
        let choices: [(value: PlanReviewFocus?, label: String)] = [(nil, "Feature brief")] + AuditPlans.focuses(for: kind).map { ($0, AuditPlans.title($0)) }
        let audit = model.planType.flatMap { AuditPlans.focuses(for: kind).contains($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: Space.md) {
            SegmentedPill(options: choices, selection: Binding(get: { audit }, set: { model.planType = $0 })).fixedSize()
                .accessibilityLabel("Plan type")
            if let audit {
                Text(AuditPlans.summary(audit, kind: kind)).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                LabeledField(label: "Focus", hint: "Optional. A screen, a flow, or a worry to start from. Leave it empty to audit the whole product.") {
                    KitField(placeholder: audit == .security ? "Payments and the admin area" : "Onboarding and the first session", text: focusBinding)
                }
                Button("Create Plan with \(agent)") { model.planAudit(audit, focus: focus, in: product); model.planFocusDrafts[product.id] = ""; onStart() }
                    .buttonStyle(.kit(.primary)).disabled(product.isDemo || !product.hasLocal)
                    .help("\(agent) audits \(product.name) and writes a plan of fixes. You review and edit the steps before anything is built.")
            } else {
                briefEditor(agent: agent)
            }
        }
    }

    @ViewBuilder private func briefEditor(agent: String) -> some View {
        HStack(spacing: Space.sm) {
            Text("Feature brief").kitType(.labelMedium, Ink.text)
            Spacer()
            if !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Draft kept across tabs").kitType(.meta, Ink.text3)
            }
        }
        TextEditor(text: briefBinding)
            .font(.body).foregroundStyle(Ink.text)
            .scrollContentBackground(.hidden)
            .padding(Space.sm)
            .frame(minHeight: 160, maxHeight: 240)
            .background(Ink.panel2, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
            .accessibilityLabel("Feature brief")
            .overlay(alignment: .topLeading) {
                if brief.isEmpty {
                    Text("Paste your feature prompt here…").kitType(.label, Ink.text3)
                        .padding(Space.md).allowsHitTesting(false)
                }
            }
        Text("\(brief.count.formatted()) / 250,000 characters · Saved locally with the plan")
            .kitType(.meta, Ink.text2)
        DisclosureGroup("Import a plan from your web conversation") {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("Paste the JSON returned by your planning conversation. Review the imported tasks before starting development.")
                    .kitType(.meta, Ink.text2)
                TextEditor(text: importedPlanBinding)
                    .font(.system(.caption, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(Space.sm)
                    .frame(height: 160)
                    .background(Ink.panel2, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
                    .accessibilityLabel("Plan JSON")
                HStack {
                    Button("Copy Planning Instructions") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(PlanWorkspace.importInstructions, forType: .string)
                    }.buttonStyle(.kit(.secondary))
                    Button("Import Plan") {
                        if model.importFeaturePlan(brief: brief, json: importedPlan, product: product) {
                            model.planBriefDrafts[product.id] = ""
                            model.planImportDrafts[product.id] = ""
                            onStart()
                        }
                    }
                        .buttonStyle(.kit(.secondary))
                        .disabled(invalidBrief || importedPlan.isEmpty)
                }
            }
            .padding(.top, Space.xs)
        }
        Button("Create Plan with \(agent)") {
            model.planFeature(brief, in: product)
            model.planBriefDrafts[product.id] = ""
            onStart()
        }
        .buttonStyle(.kit(.primary)).disabled(invalidBrief)
    }

    private var invalidBrief: Bool {
        product.isDemo || !product.hasLocal || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || brief.count > PlanWorkspace.maxBriefCharacters
    }
}

extension AppModel {
    /// Adds plans an agent wrote with `forgedeck plan add` to their products' Plans, ready to review, saves, writes
    /// each plan's task files, then deletes the queued files.
    func importPlanInbox() {
        guard loadError == nil else { return }
        let (pending, unreadable) = PlanInbox.pending(store.location)
        guard !pending.isEmpty || !unreadable.isEmpty else { return }
        let outcome = PlanInbox.apply(pending, to: &portfolio)
        if outcome.count > 0 { saveNow() }
        PlanInbox.remove(pending.map(\.url) + unreadable)
        for (id, plan) in outcome.added {
            guard let product = product(id) else { continue }
            if let checkout = checkout(for: product) { _ = savePlanWorkspace(plan, checkout: checkout) }
            record("plan.add", product: product, detail: "from=cli steps=\(plan.steps.count)" + (plan.startedWith.map { " agent=\($0)" } ?? ""))
        }
        for entry in outcome.dropped { record("plan.add", detail: "from=cli product=\(entry.productSlug)", outcome: "dropped") }
        if !unreadable.isEmpty { record("plan.add", detail: "from=cli unreadable=\(unreadable.count)", outcome: "failed") }
        guard let first = outcome.added.first, let product = product(first.productID) else { return }
        show(outcome.count == 1 ? "New plan \u{201C}\(first.plan.name)\u{201D} in \(product.name) from the terminal. Review it under Plans."
                                : "\(outcome.count) new plans from the terminal. Review them under Plans.")
    }

    @discardableResult
    func importFeaturePlan(brief: String, json: String, product: Product) -> Bool {
        guard !product.isDemo, let checkout = checkout(for: product) else { return false }
        let text = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, brief.count <= PlanWorkspace.maxBriefCharacters else {
            show("Enter a brief of up to 250,000 characters.", isError: true)
            return false
        }
        do {
            guard json.utf8.count <= 64 * 1024,
                  var object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                show("Paste a JSON object smaller than 64 KB.", isError: true)
                return false
            }
            let waiting = FeaturePlan(request: brief)
            object["plan"] = waiting.id.uuidString
            let parsed = FeaturePlans.parse(try JSONSerialization.data(withJSONObject: object), written: .now)
            guard parsed.isUsable else { show(parsed.problems.joined(separator: " "), isError: true); return false }
            let ready = FeaturePlans.applyFiles([parsed], to: [waiting]).plans[0]
            guard savePlanWorkspace(ready, checkout: checkout) else { return false }
            update(product.id) { $0.plans = ($0.plans ?? []) + [ready] }
            record("plan.import", product: product, detail: "steps=\(ready.steps.count)")
            sheet = .plan(productID: product.id, planID: ready.id)
            return true
        } catch { show("Could not import plan JSON: \(error.localizedDescription)", isError: true); return false }
    }
}

extension AppModel {
    /// The product's running plan: the one executing, the one with an agent at work first.
    func activePlan(_ product: Product) -> FeaturePlan? {
        let running = (product.plans ?? []).filter { $0.phase == .executing }
        return running.first { runningTask($0) != nil } ?? running.first
    }

    /// What the running plan's agent is doing now, in one line: the task, the agent, its state, and when it last printed.
    func planNowLine(_ plan: FeaturePlan) -> (text: String, tone: Tone) {
        let chosen = plan.chosenSteps
        guard let index = chosen.firstIndex(where: { !$0.isDone }) else {
            return plan.isComplete ? ("Every task is done", .ok) : ("Every task is built. What's left is your check.", .warn)
        }
        let step = chosen[index]
        var parts = ["Task \(index + 1) of \(chosen.count): \(step.shownTitle)"]
        guard let running = runningTask(plan) else {
            parts.append(plan.autoContinue == true ? "starting next" : "no agent running")
            return (parts.joined(separator: " · "), plan.autoContinue == true ? .accent : .warn)
        }
        parts.append(AgentCatalog.name(running.run.program))
        let state = agentStates[running.session.id]?.state
        parts.append(state?.title ?? "Working")
        if let last = running.session.lastOutputAt { parts.append("last output \(RelativeTime.compact(last, now: now)) ago") }
        let tone: Tone = state?.needsPerson == true ? .warn : .accent
        return (parts.joined(separator: " · "), tone)
    }
}

extension AppModel {
    /// A task's status in words, its tone, and the reason, from its checkpoint and checks.
    func taskStatus(_ step: FeaturePlan.Step, in plan: FeaturePlan, product: Product, next: String?) -> (words: String, tone: Tone, help: String?) {
        if step.needsCheck { return ("Needs your check", .warn, step.personCheck?.action) }
        if step.isDone { return ("Done", .ok, step.summary) }
        if step.isSkipped { return ("Left out", .muted, nil) }
        let report = planCheckpoints[product.id]?.last { $0.checkpoint.plan == plan.id && $0.checkpoint.task == step.id }
        if let problem = planCheckpointProblems[product.id]?.last(where: { $0.plan == plan.id && $0.task == step.id }),
           report.map({ $0.written < problem.written }) ?? true {
            return ("Checkpoint unreadable", .warn, problem.problem)
        }
        if let checkpoint = report?.checkpoint {
            switch checkpoint.status {
            case .working: return ("Working", .accent, checkpoint.nextAction.isEmpty ? nil : "Next: " + checkpoint.nextAction)
            case .blocked:
                let next = checkpoint.nextAction.isEmpty ? "" : "\nNext: " + checkpoint.nextAction
                return ("Blocked", .warn, checkpoint.blockers.joined(separator: "; ") + next)
            case .paused: return ("Paused", .muted, checkpoint.nextAction.isEmpty ? nil : "Next: " + checkpoint.nextAction)
            case .completed, .needsCheck:
                if let why = PlanWorkspace.notCounted(checkpoint) { return (checkpoint.status == .needsCheck ? "Needs your check, not counted" : "Reported done, not counted", .warn, "Not counted because \(why).") }
                if let gate = step.gate, gate.run == checkpoint.run {
                    if gate.verify == .running { return ("Checking", .accent, gate.verifySummary) }
                    if gate.verify == .failed { return ("Check failed", .err, gate.verifySummary) }
                    if gate.review == .running { return ("In review", .accent, gate.reviewSummary) }
                }
                return ("Done", .ok, nil)
            }
        }
        return step.id == next ? ("Next", .accent, nil) : ("Not started", .muted, nil)
    }

}
