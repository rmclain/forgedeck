import AppKit
import ForgeDeckKit
import SwiftUI

// The overseer: watches the plan tasks running in ForgeDeck's terminals, tells why one stopped, and acts by the rules
// in OverseerSettings. A task whose agent runs out of usage moves to another agent (or waits, or asks); a task that
// reports done is checked with the product's check command and reviewed by another agent before the plan moves on;
// a task that stops with a question gets an answer from ForgeMaster when earlier decisions settle it; queued plans
// run one after another. It acts on its own only for plans set to continue automatically or queued; for others it
// suggests on the Agents board. Requests from `forgedeck request` and remote sessions arrive through OverseerInbox.

/// A plan task running in a terminal ForgeDeck started.
struct TaskRun: Hashable {
    var productID: UUID
    var planID: UUID
    var stepID: String
    var program: String
    var run: UUID
    var sessionID: UUID
    var started = Date.now
}

struct AgentStatus: Hashable {
    var state: AgentState
    var since: Date
}

/// A review session started for a finished task.
struct ReviewRun: Hashable {
    var productID: UUID
    var planID: UUID
    var stepID: String
    var reviewer: String
}

/// An autonomous helper agent session unblocking a waiting auto-continue task.
struct HelperRun: Hashable {
    var productID: UUID
    var planID: UUID
    var stepID: String
    var taskRun: UUID
    var taskSessionID: UUID
    var taskProgram: String
    var helper: String
    var round: Int
    var started: Date
    var question: String
}

struct OverseerEvent: Identifiable, Hashable {
    let id = UUID()
    var at: Date
    var text: String
    var productID: UUID?
}

/// One row on the Agents board.
struct AgentBoardRow: Identifiable, Hashable {
    var id: String
    /// nil for an agent session started outside any product, like Forge Remote.
    var productID: UUID?
    var productName: String
    var planID: UUID?
    var planName: String
    var stepID: String
    var stepTitle: String
    var program: String
    var state: AgentState
    var since: Date
    var left: Double?
    var sessionID: UUID?
    var suggestion: Failover.Decision?
    var isReview = false
    var isDemo = false
    /// An agent session outside a plan: started with Start Agent, a setup action, Forge Remote, or typed into a shell.
    var isSession = false

    /// Rows that need the person first, then out of usage, then the rest by age.
    var rank: Int { state.needsPerson ? 0 : (state.title == AgentState.outOfUsage(resetsAt: nil).title ? 1 : 2) }
}

extension AppModel {
    var overseerSettings: OverseerSettings {
        get { portfolio.settings.overseerSettings }
        set {
            portfolio.settings.overseerSettings = newValue
            save()
        }
    }

    func startOverseer() {
        Task { [weak self] in
            var lastInbox: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let stamp = OverseerInbox.stamp(self.store.location)
                if stamp != lastInbox {
                    if stamp != nil { await self.importOverseerInbox() }
                    lastInbox = OverseerInbox.stamp(self.store.location)
                }
                await self.superviseTick()
            }
        }
    }

    /// One pass of the supervisor. Called every 5 seconds while the app runs, and by the self-test.
    func superviseTick(now: Date = .now) async {
        refreshUsageForOverseer(now)
        await pollTaskFiles()
        observeTaskSessions(now)
        observeAgentSessions(now)
        await reactToStates(now)
        // What the supervisor starts on its own opens quietly, without taking the dock from the page you are on.
        terminals.quietly {
            checkAutoHelpers(now)
            checkReviews(now)
            checkCritiques(now)
            resumeWaitingTasks(now)
            runQueue(now)
        }
        saveTerminalLogs(now)
        guardTerminalMemory(now)
        writeOverseerStatus(now)
    }

    func overseerNote(_ text: String, product: Product? = nil) {
        overseerLog.append(OverseerEvent(at: .now, text: text, productID: product?.id))
        if overseerLog.count > 60 { overseerLog.removeFirst(overseerLog.count - 60) }
    }

    private func refreshUsageForOverseer(_ now: Date) {
        guard !Runtime.isAutomated, !taskRuns.isEmpty || !agentSessions.isEmpty || overseerSettings.queueActive else { return }
        if let last = overseerUsageAt, now.timeIntervalSince(last) < 300 { return }
        overseerUsageAt = now
        refreshUsage()
    }

    // MARK: Watching

    /// Re-reads the plan files of every product with a task running, when one changed. The per-session watch can end
    /// early (another agent in the same product replaces it, or 45 quiet minutes pass), and a finished task's
    /// checkpoint must never wait for a manual refresh.
    private func pollTaskFiles() async {
        let active = Set(taskRuns.values.map(\.productID)).union(reviewSessions.values.map(\.productID))
        for id in taskFileStamps.keys where !active.contains(id) { taskFileStamps[id] = nil }
        for id in active {
            guard let product = product(id), !product.isDemo else { continue }
            let current = await Task.detached { AgentFiles.stamps(product) }.value
            let before = taskFileStamps[id]
            taskFileStamps[id] = current
            if let before, AgentFiles.changed(from: before, to: current).isEmpty { continue }
            await reloadAgentFiles(product)
        }
        fixUnreadableCheckpoints()
    }

    /// A task that wrote a checkpoint ForgeDeck can't read sits idle while the plan shows it unfinished. For plans
    /// that continue on their own (or are queued), the agent is told once, in its terminal, what to fix.
    private func fixUnreadableCheckpoints() {
        for (id, run) in taskRuns {
            guard let session = terminals.sessions.first(where: { $0.id == id }), session.isRunning,
                  let product = product(run.productID), let plan = plan(run.planID, in: run.productID),
                  plan.autoContinue == true || isQueued(plan.id),
                  let problem = planCheckpointProblems[run.productID]?.last(where: { $0.plan == run.planID && $0.task == run.stepID }),
                  overseerHandled.insert("fix-\(run.run)-\(problem.written.timeIntervalSince1970)").inserted else { continue }
            session.view.pasteText(PlanWorkspace.fixMessage(plan, problem: problem))
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                session.send("\r")
            }
            record("plan.checkpoint.fix", product: product, detail: "task=\(run.stepID) by=overseer")
            overseerNote("Task \(run.stepID) of \(product.name) wrote a checkpoint \(Brand.name) can't read. Asked its agent to fix it.", product: product)
        }
    }

    private func observeTaskSessions(_ now: Date) {
        for (id, run) in taskRuns {
            guard let session = terminals.sessions.first(where: { $0.id == id }) else {
                // The person or the plan closed it.
                taskRuns[id] = nil
                pausedTasks.remove(id)
                agentStates[id] = nil
                overseerSuggestions[id] = nil
                tailStamps[id] = nil
                continue
            }
            let tail = String(session.text.suffix(4_000))
            let hash = tail.hashValue
            if tailStamps[id]?.hash != hash { tailStamps[id] = (hash, now) }
            let idle = now.timeIntervalSince(tailStamps[id]?.changed ?? now)
            let report = planCheckpoints[run.productID]?.last {
                $0.checkpoint.plan == run.planID && $0.checkpoint.task == run.stepID && $0.checkpoint.run == run.run
            }
            var exit: Int32?
            if case .exited(let code) = session.state { exit = code }
            let observation = SessionObservation(isRunning: session.isRunning, exitCode: exit, tail: tail, idleSeconds: idle,
                                                 checkpoint: report?.checkpoint.status, checkpointNext: report?.checkpoint.nextAction ?? "",
                                                 windows: AgentHeadroom.windows(run.program, usage: usage))
            let state = StopClassifier.classify(observation, now: now)
            if agentStates[id]?.state != state {
                agentStates[id] = AgentStatus(state: state, since: now)
                if state != .working, state != .completed, let product = product(run.productID) {
                    overseerNote("\(AgentCatalog.name(run.program)) on task \(run.stepID) of \(product.name): \(state.title.lowercased()). \(state.detail(now: now)).", product: product)
                    if case .stopped(let why) = state {
                        let currentPlan = plan(run.planID, in: product.id)
                        let currentStep = currentPlan?.steps.first { $0.id == run.stepID }
                        notifyAgentWaiting(product: product, plan: currentPlan, step: currentStep, program: run.program,
                                           headline: "Agent stopped without a report", reason: why, dedupeKey: "stopped-\(run.run)")
                    }
                }
            }
        }
    }

    /// Every agent in a terminal here that is not a plan task or a review: whatever started it, the overseer reads the
    /// terminal itself (its foreground program and the text on screen), so the agent never has to report in.
    private func observeAgentSessions(_ now: Date) {
        var seen = Set<UUID>()
        for session in terminals.sessions where taskRuns[session.id] == nil && reviewSessions[session.id] == nil && helperSessions[session.id] == nil {
            let id = session.id
            guard let program = SessionWatch.program(executable: session.launch.executable, foreground: session.isRunning ? session.foreground : nil) else { continue }
            let tail = String(session.text.suffix(4_000))
            let hash = tail.hashValue
            if tailStamps[id]?.hash != hash { tailStamps[id] = (hash, now) }
            let idle = now.timeIntervalSince(tailStamps[id]?.changed ?? now)
            var exit: Int32?
            if case .exited(let code) = session.state { exit = code }
            let observation = SessionObservation(isRunning: session.isRunning, exitCode: exit, tail: tail, idleSeconds: idle,
                                                 windows: AgentHeadroom.windows(program, usage: usage))
            guard let state = SessionWatch.classify(observation, now: now) else { continue }
            seen.insert(id)
            if agentSessions[id] != program { agentSessions[id] = program }
            if agentStates[id]?.state != state {
                agentStates[id] = AgentStatus(state: state, since: now)
                switch state {
                case .outOfUsage:
                    let owner = session.productID.flatMap(product)
                    overseerNote("\(AgentCatalog.name(program)) in \u{201C}\(session.title)\u{201D}: \(state.title.lowercased()). \(state.detail(now: now)).",
                                 product: owner)
                    notifyAgentWaiting(product: owner, plan: nil, step: nil, program: program,
                                       headline: "\(AgentCatalog.name(program)) ran out of usage",
                                       reason: "\(session.title): \(state.detail(now: now)).", dedupeKey: "session-limit-\(id)")
                case .waitingOnYou(let question):
                    let owner = session.productID.flatMap(product)
                    overseerNote("\(AgentCatalog.name(program)) in \u{201C}\(session.title)\u{201D}: \(state.title.lowercased()). \(state.detail(now: now)).",
                                 product: owner)
                    notifyAgentWaiting(product: owner, plan: nil, step: nil, program: program,
                                       headline: "\(AgentCatalog.name(program)) is waiting on you",
                                       reason: question.isEmpty ? "\(session.title) is waiting for input." : question,
                                       dedupeKey: "session-wait-\(id)-\(question.hashValue)")
                default: break
                }
            }
        }
        for id in agentSessions.keys where !seen.contains(id) {
            agentSessions[id] = nil
            agentStates[id] = nil
            tailStamps[id] = nil
        }
    }

    private func reactToStates(_ now: Date) async {
        for (id, status) in agentStates {
            guard let run = taskRuns[id], !pausedTasks.contains(id) else { continue }
            switch status.state {
            case .outOfUsage(let reset): await handleLimit(run, resetsAt: reset, now: now)
            case .waitingOnYou(let question): await answerIfKnown(run, question: question)
            case .blocked(let why): await answerIfKnown(run, question: why)
            default: break
            }
        }
    }

    // MARK: Pause and resume

    /// The terminal running the plan's current task, while it runs.
    func runningTask(_ plan: FeaturePlan) -> (run: TaskRun, session: TerminalSession)? {
        for run in taskRuns.values where run.planID == plan.id {
            if let session = terminals.sessions.first(where: { $0.id == run.sessionID }), session.isRunning { return (run, session) }
        }
        return nil
    }

    func isTaskPaused(_ plan: FeaturePlan) -> Bool {
        runningTask(plan).map { pausedTasks.contains($0.session.id) } ?? false
    }

    /// Stops the agent's current turn, as Esc does in its terminal. Its session and context stay open for Resume.
    func pauseTask(_ plan: FeaturePlan, in product: Product) {
        guard !product.isDemo, let (run, session) = runningTask(plan) else {
            return show("That task isn't running in a terminal here.", isError: true)
        }
        session.send(TaskPause.interrupt)
        pausedTasks.insert(session.id)
        record("plan.task.pause", product: product, detail: "task=\(run.stepID)")
        show("Paused task \(run.stepID). \(AgentCatalog.name(run.program)) stopped where it was and waits at its prompt. Resume tells it to carry on.")
    }

    func resumeTask(_ plan: FeaturePlan, in product: Product) {
        guard !product.isDemo, let (run, session) = runningTask(plan) else {
            return show("That task isn't running in a terminal here. Use Restart to pick it up in a fresh session.", isError: true)
        }
        pausedTasks.remove(session.id)
        session.view.pasteText(TaskPause.resumeLine(task: run.stepID))
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            session.send("\r")
        }
        record("plan.task.resume.manual", product: product, detail: "task=\(run.stepID)")
        show("Resumed task \(run.stepID).")
    }

    // MARK: Out of usage

    func isQueued(_ planID: UUID) -> Bool { overseerSettings.queue.contains { $0.planID == planID } }

    private func handleLimit(_ run: TaskRun, resetsAt: Date?, now: Date) async {
        guard overseerHandled.insert("limit-\(run.run)").inserted, let product = product(run.productID),
              let plan = plan(run.planID, in: product.id), let step = plan.steps.first(where: { $0.id == run.stepID }) else { return }
        let action = plan.onLimit.flatMap(OverseerSettings.OnLimit.init(rawValue:)) ?? overseerSettings.limitAction
        let installed = Set(AgentCatalog.installed().map(\.program))
        let decision = Failover.decide(action: action, current: run.program, resetsAt: resetsAt, switches: step.switches ?? 0,
                                       settings: overseerSettings, installed: installed, usage: usage, now: now)
        if plan.autoContinue == true || isQueued(plan.id) {
            await apply(decision, to: run, reason: "usage limit")
        } else {
            overseerSuggestions[run.sessionID] = decision
            let what: String = switch decision {
            case .switchTo(let choice): "Continue it with \(AgentCatalog.name(choice.program)) from Overview."
            case .waitUntil(let date, _): "It can start again \(RelativeTime.short(date, now: now)); see Overview."
            case .ask(let why): why + "."
            }
            show("\(AgentCatalog.name(run.program)) ran out of usage on task \(run.stepID) of \(product.name). \(what)")
            notifyAgentWaiting(product: product, plan: plan, step: step, program: run.program,
                               headline: "Agent ran out of usage", reason: what, dedupeKey: "limit-\(run.run)")
        }
    }

    /// Carries out a failover decision for a task.
    func apply(_ decision: Failover.Decision, to run: TaskRun, reason: String) async {
        guard let product = product(run.productID) else { return }
        overseerSuggestions[run.sessionID] = nil
        switch decision {
        case .switchTo(let choice):
            await handOff(run, to: choice.program, reason: reason)
        case .waitUntil(let date, let program):
            updatePlan(run.planID, in: product.id) { plan in
                guard let index = plan.steps.firstIndex(where: { $0.id == run.stepID }) else { return }
                plan.steps[index].waitUntil = date
                plan.steps[index].agent = program
                plan.steps[index].overseerNotes = (plan.steps[index].overseerNotes ?? []) + ["Waiting for \(AgentCatalog.name(program))'s usage to reset (\(date.formatted(date: .omitted, time: .shortened)))."]
            }
            record("overseer.wait", product: product, detail: "task=\(run.stepID) agent=\(program)")
            overseerNote("Task \(run.stepID) of \(product.name) waits for \(AgentCatalog.name(program)) to reset, \(RelativeTime.short(date, now: .now)).", product: product)
        case .ask(let why):
            overseerNote("Task \(run.stepID) of \(product.name) waits on you: \(why).", product: product)
            show("\(AgentCatalog.name(run.program)) ran out of usage on task \(run.stepID) of \(product.name). \(why).")
            let currentPlan = plan(run.planID, in: product.id)
            let currentStep = currentPlan?.steps.first { $0.id == run.stepID }
            notifyAgentWaiting(product: product, plan: currentPlan, step: currentStep, program: run.program,
                               headline: "Agent ran out of usage", reason: why, dedupeKey: "limit-ask-\(run.run)")
        }
    }

    /// Commits the work tree as a WIP commit, ends the old session, and starts the task with `program`.
    func handOff(_ run: TaskRun, to program: String, model: String? = nil, reason: String) async {
        guard let product = product(run.productID), let plan = plan(run.planID, in: product.id),
              let step = plan.steps.first(where: { $0.id == run.stepID }), !step.isDone, let checkout = checkout(for: product) else { return }
        guard ExecutableLocator.find(program) != nil else { return show("\(AgentCatalog.name(program)) is not installed.", isError: true) }
        let last = planCheckpoints[product.id]?.last { $0.checkpoint.plan == plan.id && $0.checkpoint.task == step.id }
        let age = last.map { Date.now.timeIntervalSince($0.written) }
        if let session = terminals.sessions.first(where: { $0.id == run.sessionID }) { terminals.close(session) }
        taskRuns[run.sessionID] = nil
        agentStates[run.sessionID] = nil
        let outcome = await HandoffGit().wipCommit(checkout.path, plan: plan, message: Handoff.commitMessage(step: step, from: run.program, reason: reason))
        let note = Handoff.note(from: run.program, to: program, reason: reason, outcome: outcome, checkpointAge: age)
        var line = "Moved task \(step.id) from \(AgentCatalog.name(run.program)) to \(AgentCatalog.name(program))\(AgentModelOption.clean(model).map { " (\($0))" } ?? "") (\(reason))."
        var commit = "none"
        switch outcome {
        case .committed(let sha, let branch, _): line += " WIP commit \(sha.prefix(8)) on \(branch)."; commit = String(sha.prefix(12))
        case .clean(let branch): line += " Nothing uncommitted; on \(branch)."
        case .failed(let why): line += " " + why
        }
        updatePlan(plan.id, in: product.id) { plan in
            guard let index = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
            plan.steps[index].switches = (plan.steps[index].switches ?? 0) + 1
            plan.steps[index].overseerNotes = (plan.steps[index].overseerNotes ?? []) + [line]
        }
        guard let current = self.plan(plan.id, in: product.id), let latest = self.product(product.id) else { return }
        terminals.quietly { startNextPlanTask(current, in: latest, note: note, program: program, model: model) }
        record("overseer.handoff", product: product, detail: "task=\(step.id) from=\(run.program) to=\(program) model=\(AgentModelOption.clean(model) ?? "default") commit=\(commit)")
        overseerNote(line + " (\(product.name))", product: product)
        show(line)
    }

    /// The board's button: do what the overseer suggested for a task whose plan does not continue on its own.
    func acceptSuggestion(_ row: AgentBoardRow) {
        guard let id = row.sessionID, let run = taskRuns[id], let decision = row.suggestion else { return }
        Task { await apply(decision, to: run, reason: "usage limit") }
    }

    /// Continue a running task with another agent now, whatever its state.
    func continueTask(_ row: AgentBoardRow, with program: String, model: String? = nil) {
        guard let id = row.sessionID, let run = taskRuns[id] else { return }
        Task { await handOff(run, to: program, model: model, reason: "moved by you") }
    }

    func showSession(_ row: AgentBoardRow) {
        guard let id = row.sessionID, let session = terminals.sessions.first(where: { $0.id == id }) else {
            if let product = row.productID.flatMap(product) { open(product, tab: .plans) }
            return
        }
        terminals.select(session)
        terminals.isVisible = true
    }

    // MARK: Waiting for a reset

    private func resumeWaitingTasks(_ now: Date) {
        for product in activeProducts where !product.isDemo {
            for plan in product.plans ?? [] where plan.phase == .executing {
                guard let step = plan.chosenSteps.first(where: { !$0.isDone }), let until = step.waitUntil, until <= now,
                      !taskRuns.values.contains(where: { $0.planID == plan.id }) else { continue }
                for session in terminals.sessions(for: product.id) where session.title.hasPrefix("Task:") { terminals.close(session) }
                startNextPlanTask(plan, in: product, note: "Your usage has reset. Continue this task from its checkpoint; check `git status` first.",
                                  program: step.agent)
                record("overseer.resume", product: product, detail: "task=\(step.id)")
                overseerNote("\(AgentCatalog.name(step.agent ?? portfolio.agentProgram(for: product)))'s usage reset: task \(step.id) of \(product.name) started again.", product: product)
            }
        }
    }

    // MARK: Answers from earlier decisions

    private func answerIfKnown(_ run: TaskRun, question: String) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty,
              overseerHandled.insert("answer-\(run.run)-\(question.hashValue)").inserted,
              let product = product(run.productID), let plan = plan(run.planID, in: product.id),
              let step = plan.steps.first(where: { $0.id == run.stepID }), let checkout = product.primaryCheckout else { return }

        let autonomous = (plan.autoContinue == true || isQueued(plan.id)) && overseerSettings.autoHelper

        if overseerSettings.answerFromMemory {
            let decisionsURL = URL(fileURLWithPath: checkout.path).appending(path: PlanWorkspace.path(plan) + "/decisions.md")
            let decisions = try? String(contentsOf: decisionsURL, encoding: .utf8)
            let sources = ForgeMaster.sources(plan: plan, step: step, decisionsFile: decisions, product: product)
            if !sources.isEmpty,
               let text = await runForgeMaster(ForgeMaster.answerPrompt(question: question, task: "\(step.id) — \(step.title)", sources: sources)),
               let answer = ForgeMaster.parseAnswer(text, sources: sources) {
                let line = ForgeMaster.answerLine(answer)
                deliverAnswer(line, to: run, plan: plan, product: product)
                let short = question.count > 80 ? String(question.prefix(79)) + "…" : question
                updatePlan(plan.id, in: product.id) { plan in
                    guard let index = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
                    plan.steps[index].overseerNotes = (plan.steps[index].overseerNotes ?? []) + ["Answered \u{201C}\(short)\u{201D} from \(answer.source): \(answer.text)"]
                }
                record("overseer.answer", product: product, detail: "task=\(step.id) source=\(answer.source)")
                overseerNote("ForgeMaster answered task \(step.id) of \(product.name) from \(answer.source).", product: product)
                show("ForgeMaster answered task \(step.id)'s question from \(answer.source).")
                return
            }
        }

        // For auto-continuing or queued plans, hand off to a helper agent to test/check/decide instead of stalling.
        if autonomous {
            startAutoHelper(run, plan: plan, step: step, product: product, checkout: checkout, question: question)
            return
        }
        overseerNote("ForgeMaster found no earlier decision that answers task \(step.id) of \(product.name). It waits on you.", product: product)
        notifyAgentWaiting(product: product, plan: plan, step: step, program: run.program,
                           headline: "Agent is waiting on you", reason: question, dedupeKey: "answer-\(run.run)-\(question.hashValue)")
    }

    private func deliverAnswer(_ line: String, to run: TaskRun, plan: FeaturePlan, product: Product) {
        if let session = terminals.sessions.first(where: { $0.id == run.sessionID }), session.isRunning {
            session.view.pasteText(line)
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                session.send("\r")
            }
        } else {
            terminals.quietly { startNextPlanTask(plan, in: product, note: line, program: run.program) }
        }
    }

    private func startAutoHelper(_ run: TaskRun, plan: FeaturePlan, step: FeaturePlan.Step, product: Product, checkout: LocalCheckout, question: String) {
        guard !Runtime.isAutomated else { return }
        if let humanReason = AutoHelper.requiresHuman(question) {
            overseerNote("Task \(step.id) of \(product.name) waits on you (\(humanReason)).", product: product)
            notifyAgentWaiting(product: product, plan: plan, step: step, program: run.program,
                               headline: "Agent needs you", reason: "\(question)\n\nRequires human action (\(humanReason)).",
                               dedupeKey: "helper-human-\(run.run)-\(question.hashValue)")
            return
        }
        // Don't start a second helper while one is already active for this task run.
        guard !helperSessions.values.contains(where: { $0.taskRun == run.run }) else { return }
        let used = helperRounds[run.run] ?? 0
        guard used < AutoHelper.maxRoundsPerRun else {
            overseerNote("Task \(step.id) of \(product.name) already used \(used) autonomous helper rounds. It waits on you.", product: product)
            notifyAgentWaiting(product: product, plan: plan, step: step, program: run.program,
                               headline: "Agent needs you",
                               reason: "\(question)\n\nAlready used \(used) autonomous helper rounds.",
                               dedupeKey: "helper-max-\(run.run)")
            return
        }
        let installed = Set(AgentCatalog.installed().map(\.program))
        // Prefer another agent with headroom; fall back to the same agent if only one is installed.
        let helperProgram = AgentHeadroom.pick(order: overseerSettings.order, excluding: [run.program], installed: installed, usage: usage,
                                               minimumLeft: overseerSettings.minimumLeft)?.program
            ?? (installed.contains(run.program) ? run.program : installed.first)
        guard let helperProgram else {
            overseerNote("No agent available to help task \(step.id) of \(product.name). It waits on you.", product: product)
            notifyAgentWaiting(product: product, plan: plan, step: step, program: run.program,
                               headline: "Agent needs you", reason: "\(question)\n\nNo helper agent is available.",
                               dedupeKey: "helper-none-\(run.run)")
            return
        }
        let round = used + 1
        helperRounds[run.run] = round
        let tail = terminals.sessions.first(where: { $0.id == run.sessionID }).map { Toolbox.stripANSI(String($0.text.suffix(4_000))) } ?? ""
        let relPath = AutoHelper.reportRelativePath(plan: plan, run: run.run, round: round)
        AutoHelper.removeReport(plan: plan, run: run.run, round: round, folder: checkout.path)
        let prompt = AutoHelper.prompt(plan: plan, step: step, question: question, terminalTail: tail, reportRelativePath: relPath, round: round)
        let selected = terminals.selected
        let session = startSetupAgent(product, checkout: checkout, prompt: prompt, title: "Helper: Task \(step.id)", audit: "overseer.helper", program: helperProgram)
        guard let session else { return }
        if let selected, selected.id != session.id { terminals.select(selected) }
        helperSessions[session.id] = HelperRun(productID: product.id, planID: plan.id, stepID: step.id, taskRun: run.run,
                                               taskSessionID: run.sessionID, taskProgram: run.program, helper: helperProgram,
                                               round: round, started: .now, question: question)
        overseerNote("Handed task \(step.id) of \(product.name) to \(AgentCatalog.name(helperProgram)) to check/answer autonomously (round \(round)/\(AutoHelper.maxRoundsPerRun)).", product: product)
    }

    private func checkAutoHelpers(_ now: Date) {
        for (sessionID, helper) in helperSessions {
            guard let product = product(helper.productID), let plan = plan(helper.planID, in: product.id),
                  let checkout = product.primaryCheckout else {
                helperSessions[sessionID] = nil
                continue
            }
            let report = AutoHelper.readReport(plan: plan, run: helper.taskRun, round: helper.round, folder: checkout.path)
            let live = terminals.sessions.first { $0.id == sessionID }
            let age = now.timeIntervalSince(helper.started)
            let ended = (live == nil || live?.isRunning == false) && age > 10
            guard report != nil || ended || age > AutoHelper.timeout else { continue }

            AutoHelper.removeReport(plan: plan, run: helper.taskRun, round: helper.round, folder: checkout.path)
            if let live { terminals.close(live) }
            helperSessions[sessionID] = nil

            if let report, report.action == .answer, !report.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !Redactor.looksLikeSecret(report.text) {
                let line = AutoHelper.replyLine(report, helper: helper.helper)
                let fakeRun = TaskRun(productID: helper.productID, planID: helper.planID, stepID: helper.stepID,
                                      program: helper.taskProgram, run: helper.taskRun, sessionID: helper.taskSessionID)
                deliverAnswer(line, to: fakeRun, plan: plan, product: product)
                updatePlan(plan.id, in: product.id) { plan in
                    guard let index = plan.steps.firstIndex(where: { $0.id == helper.stepID }) else { return }
                    plan.steps[index].overseerNotes = (plan.steps[index].overseerNotes ?? []) + ["\(AgentCatalog.name(helper.helper)) helper: \(report.summary)"]
                }
                record("overseer.helper.answered", product: product, detail: "task=\(helper.stepID) helper=\(helper.helper) round=\(helper.round)")
                overseerNote("\(AgentCatalog.name(helper.helper)) unblocked task \(helper.stepID) of \(product.name): \(report.summary)", product: product)
            } else {
                let why = (report?.summary.isEmpty == false ? report!.summary : nil) ?? (age > AutoHelper.timeout ? "helper timed out" : "helper exited without an answer")
                record("overseer.helper.human", product: product, detail: "task=\(helper.stepID) helper=\(helper.helper) round=\(helper.round)")
                overseerNote("Task \(helper.stepID) of \(product.name) waits on you: \(why).", product: product)
                let step = plan.steps.first { $0.id == helper.stepID }
                notifyAgentWaiting(product: product, plan: plan, step: step, program: helper.taskProgram,
                                   headline: "Agent needs you", reason: "\(helper.question)\n\nHelper stopped: \(why).",
                                   dedupeKey: "helper-stop-\(helper.taskRun)-\(helper.round)")
            }
        }
    }

    /// Runs ForgeMaster once, within the daily limit. nil when it can't run or didn't answer.
    func runForgeMaster(_ prompt: String) async -> String? {
        let settings = overseerSettings
        let runner: any ProcessRunning
        if let fake = forgeMasterRunner { runner = fake } else if Runtime.isAutomated { return nil } else { runner = SystemProcessRunner() }
        let program = ForgeMaster.programs.contains(settings.forgeMasterProgram) ? settings.forgeMasterProgram : "claude"
        guard let url = forgeMasterRunner != nil ? URL(fileURLWithPath: "/usr/bin/" + program) : ExecutableLocator.find(program) else {
            overseerNote("ForgeMaster needs \(AgentCatalog.name(program)), which is not installed.")
            return nil
        }
        var budget = Self.wakeBudget
        guard budget.allows(limit: settings.dailyWakeLimit, on: .now) else {
            overseerNote("ForgeMaster reached today's limit of \(settings.dailyWakeLimit) runs (Settings › Overseer).")
            return nil
        }
        guard let request = ForgeMaster.request(program: url, model: settings.forgeMasterModel, prompt: prompt) else { return nil }
        budget = budget.spending(on: .now)
        Self.wakeBudget = budget
        forgeMasterBusy = true
        defer { forgeMasterBusy = false }
        guard let result = try? await runner.run(request), result.ok else {
            overseerNote("ForgeMaster (\(AgentCatalog.name(program))) did not answer.")
            return nil
        }
        return result.stdout
    }

    /// ForgeMaster's runs today. Kept in user defaults, except in test runs.
    nonisolated(unsafe) private static var testBudget = ForgeMaster.WakeBudget(day: "", count: 0)
    static var wakeBudget: ForgeMaster.WakeBudget {
        get {
            if Runtime.isAutomated { return testBudget }
            guard let data = UserDefaults.standard.data(forKey: "forgemaster.budget"),
                  let budget = try? JSONDecoder().decode(ForgeMaster.WakeBudget.self, from: data) else { return .init(day: "", count: 0) }
            return budget
        }
        set {
            if Runtime.isAutomated { testBudget = newValue; return }
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "forgemaster.budget")
        }
    }

    var forgeMasterRunsToday: Int { Self.wakeBudget.used(on: now) }

    // MARK: Checking a finished task

    /// Completed checkpoints that may count now. Others wait for the check command or the review, which this starts.
    func gatedReports(_ reports: [PlanWorkspace.Report], productID: UUID) -> [PlanWorkspace.Report] {
        guard let product = product(productID), !product.isDemo else { return reports }
        var out: [PlanWorkspace.Report] = []
        for report in reports {
            let c = report.checkpoint
            guard c.status == .completed, PlanWorkspace.notCounted(c) == nil,
                  let plan = product.plans?.first(where: { $0.id == c.plan }), plan.phase == .executing,
                  let step = plan.steps.first(where: { $0.id == c.task }), !step.isDone else {
                out.append(report)
                continue
            }
            let verify = overseerSettings.verifyTasks && TaskCheck.recipe(for: product) != nil
            let review = plan.review ?? overseerSettings.reviewTasks
            switch TaskGate.next(step.gate, run: c.run, verify: verify, review: review) {
            case .count: out.append(report)
            case .wait: continue
            case .verify: startCheck(product, plan: plan, step: step, report: report)
            case .verifyFailed: handleFailedCheck(product, plan: plan, step: step, run: c.run)
            case .review: startReview(product, plan: plan, step: step, report: report)
            }
        }
        return out
    }

    func setGate(_ productID: UUID, planID: UUID, stepID: String, run: UUID, _ change: (inout TaskGate) -> Void) {
        updatePlan(planID, in: productID) { plan in
            guard let index = plan.steps.firstIndex(where: { $0.id == stepID }) else { return }
            var gate = plan.steps[index].gate?.run == run ? plan.steps[index].gate! : TaskGate(run: run)
            change(&gate)
            plan.steps[index].gate = gate
        }
    }

    private func startCheck(_ product: Product, plan: FeaturePlan, step: FeaturePlan.Step, report: PlanWorkspace.Report) {
        let run = report.checkpoint.run
        guard overseerHandled.insert("check-\(run)").inserted, let recipe = TaskCheck.recipe(for: product) else { return }
        setGate(product.id, planID: plan.id, stepID: step.id, run: run) { gate in
            gate.verify = .running
            gate.verifySummary = "Running \(recipe.label)"
        }
        overseerNote("Task \(step.id) of \(product.name) reports done. Checking it with \(recipe.label).", product: product)
        let folder = report.checkoutPath
        Task {
            let result = await TaskCheck.run(recipe, checkout: folder)
            checkResults[run] = result
            setGate(product.id, planID: plan.id, stepID: step.id, run: run) { gate in
                gate.verify = result.passed ? .passed : .failed
                gate.verifySummary = result.summary
            }
            record("overseer.check", product: product, detail: "task=\(step.id) recipe=\(recipe.label) passed=\(result.passed)")
            overseerNote("Task \(step.id) of \(product.name): \(result.summary).", product: product)
            await reloadAgentFiles(product)
        }
    }

    private func handleFailedCheck(_ product: Product, plan: FeaturePlan, step: FeaturePlan.Step, run: UUID) {
        guard overseerHandled.insert("checkfail-\(run)").inserted else { return }
        if plan.autoContinue == true || isQueued(plan.id) {
            sendBackFailedCheck(plan, step: step, in: product)
        } else {
            let reason = step.gate?.verifySummary ?? "its check failed"
            show("Task \(step.id) of \(product.name) reported done, but \(reason). Send it back from the plan.", isError: true)
            notifyAgentWaiting(product: product, plan: plan, step: step, program: step.agent ?? portfolio.agentProgram(for: product),
                               headline: "Task check failed", reason: "Task \(step.id) reported done, but \(reason).",
                               dedupeKey: "checkfail-\(run)")
        }
    }

    /// Starts the task again with the failed check's output, so its agent fixes the cause.
    func sendBackFailedCheck(_ plan: FeaturePlan, step: FeaturePlan.Step, in product: Product) {
        guard !product.isDemo else { return }
        let resumes = step.resumes ?? 0
        guard resumes < PlanWorkspace.maxResumes else {
            overseerNote("Task \(step.id) of \(product.name) failed its check \(resumes + 1) times. It waits on you.", product: product)
            notifyAgentWaiting(product: product, plan: plan, step: step, program: step.agent ?? portfolio.agentProgram(for: product),
                               headline: "Task check failed repeatedly",
                               reason: "Task \(step.id) failed its check \(resumes + 1) times and waits on you.",
                               dedupeKey: "checkmax-\(plan.id)-\(step.id)-\(resumes)")
            return show("Task \(step.id) failed its check again. Look at it yourself, or use Mark Done.", isError: true)
        }
        let result = step.gate.flatMap { checkResults[$0.run] }
        let note = result.map(TaskCheck.fixNote) ?? "ForgeDeck's check command failed after you reported this task completed. Run it, fix the cause, and write a new checkpoint."
        updatePlan(plan.id, in: product.id) { plan in
            guard let index = plan.steps.firstIndex(where: { $0.id == step.id }) else { return }
            plan.steps[index].resumes = resumes + 1
            plan.steps[index].overseerNotes = (plan.steps[index].overseerNotes ?? []) + ["Sent back: \(step.gate?.verifySummary ?? "the check failed")."]
        }
        for session in terminals.sessions(for: product.id) where session.title.hasPrefix("Task:") { terminals.close(session) }
        guard let current = self.plan(plan.id, in: product.id) else { return }
        startNextPlanTask(current, in: self.product(product.id) ?? product, note: note, program: step.agent)
        record("overseer.check.sendback", product: product, detail: "task=\(step.id)")
        overseerNote("Task \(step.id) of \(product.name) went back to its agent with the failed check's output.", product: product)
    }

    // MARK: Review by another agent

    private func startReview(_ product: Product, plan: FeaturePlan, step: FeaturePlan.Step, report: PlanWorkspace.Report) {
        let run = report.checkpoint.run
        guard overseerHandled.insert("review-\(run)").inserted else { return }
        let author = step.agent ?? portfolio.agentProgram(for: product)
        let installed = Set(AgentCatalog.installed().map(\.program))
        // Test runs never start a real agent.
        guard !Runtime.isAutomated else {
            setGate(product.id, planID: plan.id, stepID: step.id, run: run) { gate in
                gate.review = .skipped
                gate.reviewSummary = "Not reviewed: a test run starts no agents"
            }
            Task { await reloadAgentFiles(product) }
            return
        }
        guard let choice = AgentHeadroom.pick(order: overseerSettings.order, excluding: [author], installed: installed, usage: usage,
                                              minimumLeft: overseerSettings.minimumLeft) else {
            setGate(product.id, planID: plan.id, stepID: step.id, run: run) { gate in
                gate.review = .skipped
                gate.reviewSummary = "Not reviewed: no other agent has \(Int(overseerSettings.minimumLeft))% left"
            }
            Task { await reloadAgentFiles(product) }
            return
        }
        guard let checkout = product.checkouts.first(where: { $0.path == report.checkoutPath }) ?? product.primaryCheckout else { return }
        let base = PlanWorkspace.dispatchBase(plan, step: step, folder: checkout.path)?.base
        setGate(product.id, planID: plan.id, stepID: step.id, run: run) { gate in
            gate.review = .running
            gate.reviewer = choice.program
            gate.reviewStarted = .now
            gate.reviewSummary = "Review by \(AgentCatalog.name(choice.program))"
        }
        let title = step.shownTitle.count > 24 ? String(step.shownTitle.prefix(23)) + "…" : step.shownTitle
        let session = startSetupAgent(product, checkout: checkout,
                                      prompt: TaskReview.prompt(plan, step: step, run: run, author: author, base: base),
                                      title: "Review: " + title, audit: "plan.task.review", program: choice.program)
        if let session { reviewSessions[session.id] = ReviewRun(productID: product.id, planID: plan.id, stepID: step.id, reviewer: choice.program) }
        overseerNote("\(AgentCatalog.name(choice.program)) is reviewing task \(step.id) of \(product.name), written by \(AgentCatalog.name(author)).", product: product)
    }

    /// The finished checkpoint a task's review reads, if the task has one.
    func reviewableReport(_ plan: FeaturePlan, step: FeaturePlan.Step, in product: Product) -> PlanWorkspace.Report? {
        planCheckpoints[product.id]?.last {
            $0.checkpoint.plan == plan.id && $0.checkpoint.task == step.id && $0.checkpoint.status == .completed
        }
    }

    /// Review: another agent reviews a finished task's changes now. Its important findings become a step after the task.
    func reviewTask(_ plan: FeaturePlan, step: FeaturePlan.Step, in product: Product) {
        guard !product.isDemo else { return }
        guard let report = reviewableReport(plan, step: step, in: product) else {
            return show("Task \(step.id) has no finished checkpoint to review yet.", isError: true)
        }
        guard step.gate?.review != .running else { return }
        overseerHandled.remove("review-\(report.checkpoint.run)")
        startReview(product, plan: plan, step: step, report: report)
    }

    private func checkReviews(_ now: Date) {
        for product in activeProducts where !product.isDemo {
            // A review asked for by hand can run after the plan is done.
            for plan in product.plans ?? [] where plan.phase == .executing || plan.phase == .done {
                for step in plan.steps {
                    guard let gate = step.gate, gate.review == .running else { continue }
                    let started = gate.reviewStarted ?? .distantPast
                    let session = reviewSessions.first { $0.value.planID == plan.id && $0.value.stepID == step.id }
                    var found: TaskReview.Outcome = .none
                    for checkout in product.checkouts {
                        found = TaskReview.read(plan, step: step, run: gate.run, folder: checkout.path, since: started)
                        if case .none = found { continue }
                        break
                    }
                    let live = session.flatMap { entry in terminals.sessions.first { $0.id == entry.key } }
                    switch found {
                    case .review(let file):
                        finishReview(product, plan: plan, step: step, gate: gate, file: file)
                    case .problem(let why):
                        endReview(product, plan: plan, step: step, gate: gate, status: .skipped, summary: "Review not used: \(why)")
                    case .none:
                        let ended = session != nil && (live == nil || live?.isRunning == false) && now.timeIntervalSince(started) > 20
                        if ended || now.timeIntervalSince(started) > TaskGate.reviewTimeout {
                            endReview(product, plan: plan, step: step, gate: gate, status: .skipped,
                                      summary: "Not reviewed: \(AgentCatalog.name(gate.reviewer ?? "")) wrote no review")
                        }
                    }
                }
            }
        }
    }

    private func finishReview(_ product: Product, plan: FeaturePlan, step: FeaturePlan.Step, gate: TaskGate, file: TaskReview.File) {
        let reviewer = gate.reviewer ?? "the reviewer"
        let fix = TaskReview.fixStep(file, after: step, reviewer: reviewer, in: plan)
        endReview(product, plan: plan, step: step, gate: gate, status: fix == nil ? .passed : .failed, summary: TaskReview.summary(file, reviewer: reviewer))
        if let fix {
            updatePlan(plan.id, in: product.id) { plan in
                guard let index = plan.steps.firstIndex(where: { $0.id == step.id }), !plan.steps.contains(where: { $0.id == fix.id }) else { return }
                plan.steps.insert(fix, at: index + 1)
                // A fix found after the plan finished opens it again, so the fix can run.
                if plan.phase == .done { plan.phase = .executing; plan.doneAt = nil }
            }
            if let current = self.plan(plan.id, in: product.id), let checkout = product.primaryCheckout { _ = savePlanWorkspace(current, checkout: checkout) }
            record("overseer.review.fix", product: product, detail: "task=\(step.id) step=\(fix.id)")
            overseerNote("The review of task \(step.id) of \(product.name) found something to fix: added step \(fix.id).", product: product)
        }
    }

    private func endReview(_ product: Product, plan: FeaturePlan, step: FeaturePlan.Step, gate: TaskGate, status: TaskGate.Status, summary: String) {
        setGate(product.id, planID: plan.id, stepID: step.id, run: gate.run) { gate in
            gate.review = status
            gate.reviewSummary = summary
        }
        for (id, review) in reviewSessions where review.planID == plan.id && review.stepID == step.id {
            if let session = terminals.sessions.first(where: { $0.id == id }) { terminals.close(session) }
            reviewSessions[id] = nil
        }
        record("overseer.review", product: product, detail: "task=\(step.id) result=\(status.rawValue)")
        overseerNote("Task \(step.id) of \(product.name): \(summary).", product: product)
        Task { await reloadAgentFiles(product) }
    }

    // MARK: Queue

    func queuePlan(_ plan: FeaturePlan, in product: Product) {
        guard !product.isDemo, OverseerQueue.isQueueable(plan), !isQueued(plan.id) else { return }
        overseerSettings.queue.append(.init(productID: product.id, planID: plan.id))
        record("overseer.queue.add", product: product, detail: "steps=\(plan.chosenSteps.count)")
        show("Queued \u{201C}\(plan.name)\u{201D}" + (plan.phase == .ready ? ". Starting it from the queue approves it as it is." : "."))
    }

    func unqueue(_ planID: UUID) {
        overseerSettings.queue.removeAll { $0.planID == planID }
        overseerHandled.remove("queue-\(planID)")
    }

    func moveQueued(_ planID: UUID, by offset: Int) {
        var settings = overseerSettings
        guard let index = settings.queue.firstIndex(where: { $0.planID == planID }) else { return }
        let target = min(max(0, index + offset), settings.queue.count - 1)
        settings.queue.swapAt(index, target)
        overseerSettings = settings
    }

    /// Starts the queue now, or at `at`.
    func startQueue(at: Date? = nil) {
        guard !overseerSettings.queue.isEmpty else { return show("The queue is empty. Queue a plan from its Plans tab.", isError: true) }
        queueCompletedPlans = []
        var settings = overseerSettings
        settings.queueActive = true
        settings.queueStartsAt = at
        overseerSettings = settings
        record("overseer.queue.start", detail: "plans=\(settings.queue.count)")
        show(at.map { "The queue starts \($0.formatted(date: .omitted, time: .shortened))." } ?? "The queue is running.")
        Task { await superviseTick() }
    }

    func stopQueue() {
        var settings = overseerSettings
        settings.queueActive = false
        overseerSettings = settings
        record("overseer.queue.stop")
        show("The queue stopped. Tasks already running go on; nothing new starts.")
    }

    private func runQueue(_ now: Date) {
        var settings = overseerSettings
        guard OverseerQueue.isDue(settings, now: now) else { return }
        let finished = Set(settings.queue.filter { item in plan(item.planID, in: item.productID).map { $0.phase == .done } ?? true }.map(\.planID))
        if !finished.isEmpty {
            for item in settings.queue where finished.contains(item.planID) {
                let prodName = product(item.productID)?.name ?? "Product"
                let planName = plan(item.planID, in: item.productID)?.name ?? "a plan"
                queueCompletedPlans.append((productName: prodName, planName: planName))
                overseerNote("Queue: \u{201C}\(planName)\u{201D} is done.", product: product(item.productID))
            }
            settings.queue.removeAll { finished.contains($0.planID) }
            if settings.queue.isEmpty {
                settings.queueActive = false
                let completed = queueCompletedPlans
                queueCompletedPlans = []
                overseerNote("The queue is finished.")
                show("The queue is finished.")
                notifyQueueFinished(completed: completed)
            }
            overseerSettings = settings
            if settings.queue.isEmpty { return }
        }
        let busy = Set(taskRuns.values.map(\.planID)).union(settings.queue.compactMap { item -> UUID? in
            guard let plan = plan(item.planID, in: item.productID) else { return nil }
            let gated = plan.steps.contains { $0.gate?.verify == .running || $0.gate?.review == .running || $0.waitUntil != nil }
            return gated ? plan.id : nil
        })
        let stuck = Set(settings.queue.filter { overseerHandled.contains("queue-\($0.planID)") && !busy.contains($0.planID) }.map(\.planID))
        for item in OverseerQueue.toStart(settings, running: busy, finished: finished, stuck: stuck) { startQueued(item) }
    }

    private func startQueued(_ item: OverseerSettings.QueueItem) {
        guard overseerHandled.insert("queue-\(item.planID)").inserted, let product = product(item.productID),
              var plan = plan(item.planID, in: product.id), let checkout = product.primaryCheckout else { return }
        if plan.phase == .ready {
            let notes = Dictionary(uniqueKeysWithValues: plan.steps.compactMap { step in step.note.map { (step.id, $0) } })
            guard let approved = recordExecution(plan.id, in: product, skipped: Set(plan.steps.filter(\.isSkipped).map(\.id)), notes: notes) else { return }
            plan = approved
        }
        updatePlan(plan.id, in: product.id) { $0.autoContinue = true }
        guard let current = self.plan(plan.id, in: product.id), savePlanWorkspace(current, checkout: checkout),
              let step = current.chosenSteps.first(where: { !$0.isDone }) else { return }
        let preferred = step.agent ?? portfolio.agentProgram(for: product)
        let installed = Set(AgentCatalog.installed().map(\.program))
        let enough = (AgentHeadroom.left(preferred, usage: usage) ?? 100) >= overseerSettings.minimumLeft && installed.contains(preferred)
        let program = enough ? preferred : AgentHeadroom.pick(order: overseerSettings.order, excluding: [], installed: installed, usage: usage,
                                                              minimumLeft: overseerSettings.minimumLeft)?.program ?? preferred
        startNextPlanTask(current, in: self.product(product.id) ?? product, program: program)
        record("overseer.queue.run", product: product, detail: "agent=\(program)")
        overseerNote("Queue: started \u{201C}\(current.name)\u{201D} in \(product.name) with \(AgentCatalog.name(program)).", product: product)
    }

    // MARK: Requests from the command line and remote sessions

    func importOverseerInbox() async {
        let location = store.location
        let (items, unreadable) = await Task.detached { OverseerInbox.pending(location) }.value
        OverseerInbox.remove(unreadable)
        for item in items {
            await applyRequest(item.request)
            OverseerInbox.remove([item.url])
        }
    }

    func findProduct(_ text: String) -> Product? {
        if let exact = portfolio.product(slug: text) { return exact }
        if case .one(let product) = ProductFinder.find(text, in: activeProducts) { return product }
        return nil
    }

    func applyRequest(_ request: OverseerInbox.Request) async {
        let product = request.product.flatMap(findProduct)
        record("overseer.request", product: product, detail: "kind=\(request.kind.rawValue) source=\(request.source)")
        let from = request.source == "remote" ? "a remote session" : "the command line"
        switch request.kind {
        case .switchAgent:
            guard let product, let agent = request.agent else { return overseerNote("A request from \(from) named no product \(Brand.name) knows.") }
            if let run = taskRuns.values.first(where: { $0.productID == product.id }) {
                await handOff(run, to: agent, reason: "asked from \(from)")
            } else if let plan = product.plans?.first(where: { $0.phase == .executing && $0.chosenSteps.contains { !$0.isDone } }) {
                terminals.quietly { startNextPlanTask(plan, in: product, program: agent) }
                overseerNote("Started task in \(product.name) with \(AgentCatalog.name(agent)), asked from \(from).", product: product)
            } else {
                overseerNote("\(product.name) has no running plan task to move (asked from \(from)).", product: product)
            }
        case .queue:
            guard let product else { return overseerNote("A queue request from \(from) named no product \(Brand.name) knows.") }
            let plan = request.plan.flatMap { self.plan($0, in: product.id) } ?? product.plans?.last(where: OverseerQueue.isQueueable)
            guard let plan, OverseerQueue.isQueueable(plan) else { return overseerNote("\(product.name) has no plan ready to queue.", product: product) }
            queuePlan(plan, in: product)
            overseerNote("Queued \u{201C}\(plan.name)\u{201D} in \(product.name), asked from \(from).", product: product)
        case .startQueue:
            startQueue(at: request.at)
        case .groups:
            let proposals = (request.groups ?? [:]).compactMap { slug, group -> ForgeMaster.GroupProposal? in
                guard let product = findProduct(slug), !product.isDemo, product.group != group else { return nil }
                return ForgeMaster.GroupProposal(productID: product.id, from: product.group, to: group)
            }
            guard !proposals.isEmpty else { return }
            groupProposals = proposals.sorted { $0.to < $1.to }
            if sheet == nil { sheet = .groupProposals }
            show("Suggested sidebar groups from \(from). Review them before they change anything" + (sheet == nil || isGroupSheet ? "." : ": Overview › Agents."))
        case .answer:
            guard let product, let text = request.text,
                  let run = taskRuns.values.first(where: { $0.productID == product.id }),
                  let session = terminals.sessions.first(where: { $0.id == run.sessionID }), session.isRunning else {
                return overseerNote("No running task in \(request.product ?? "that product") to answer (asked from \(from)).")
            }
            session.view.pasteText(text.replacingOccurrences(of: "\n", with: " "))
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                session.send("\r")
            }
            overseerNote("Answered task \(run.stepID) of \(product.name) from \(from).", product: product)
        }
    }

    // MARK: Sidebar groups

    func suggestGroups() {
        let products = activeProducts.filter { !$0.isDemo }
        guard products.count >= 2 else { return show("Sidebar groups need at least two of your own products.", isError: true) }
        Task {
            guard let text = await runForgeMaster(ForgeMaster.groupPrompt(products)) else {
                return show("ForgeMaster could not run. Check Settings › Overseer.", isError: true)
            }
            let proposals = ForgeMaster.parseGroups(text, products: products)
            guard !proposals.isEmpty else { return show("ForgeMaster would keep the groups as they are.") }
            groupProposals = proposals.sorted { $0.to < $1.to }
            sheet = .groupProposals
        }
    }

    var isGroupSheet: Bool { if case .groupProposals = sheet { true } else { false } }

    func applyGroupProposals(_ chosen: Set<UUID>) {
        let picked = groupProposals.filter { chosen.contains($0.productID) }
        let changed = ForgeMaster.apply(picked, to: &portfolio)
        groupProposals = []
        sheet = nil
        save()
        record("overseer.groups", detail: "changed=\(changed)")
        show("Moved \(changed) product\(changed == 1 ? "" : "s") to new groups.")
    }

    // MARK: Experience critic

    /// The agent Automatic audits with: another agent than the plan's, with usage left. With no other agent, a fresh
    /// session of the same one still reads the plan with new eyes.
    func auditor(for plan: FeaturePlan, in product: Product, installed: Set<String>) -> String? {
        let author = plan.startedWith ?? portfolio.agentProgram(for: product)
        let other = AgentHeadroom.pick(order: overseerSettings.order, excluding: [author], installed: installed, usage: usage,
                                       minimumLeft: overseerSettings.minimumLeft)?.program
        return other ?? (installed.contains(author) ? author : nil)
    }

    /// Has another agent read a ready plan as the product's players, users, or developers would, and list what it leaves
    /// out for them. The critic writes one file; findings become steps or notes only when the person adds them.
    /// - focuses: the reviews to run; the product type's defaults when nil.
    /// - critic: the agent that reviews; another agent than the plan's own when nil.
    /// - criticModel: the model the critic starts with; its model for the product when nil.
    func startCritique(_ plan: FeaturePlan, in product: Product, focuses chosenFocuses: [PlanReviewFocus]? = nil, critic chosen: String? = nil,
                       criticModel: String? = nil) {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id), current.phase == .ready else { return }
        guard let checkout = product.primaryCheckout else { return show("\(product.name) has no folder for a reviewer to read.", isError: true) }
        let kind = product.kind
        let focuses = (chosenFocuses ?? []).isEmpty ? PlanReviewFocus.defaults(for: kind) : chosenFocuses!
        let author = current.startedWith ?? portfolio.agentProgram(for: product)
        // Test runs never start a real agent: the review waits for a file the test writes.
        if Runtime.isAutomated {
            updatePlan(plan.id, in: product.id) { $0.critique = PlanCritique(status: .running, critic: chosen ?? "codex", lens: kind, focuses: focuses) }
            record("plan.critique", product: product, detail: "focus=\(focuses.map(\.rawValue).joined(separator: ","))")
            return
        }
        let installed = Set(AgentCatalog.installed().map(\.program))
        guard let critic = chosen.flatMap({ installed.contains($0) ? $0 : nil }) ?? auditor(for: current, in: product, installed: installed) else {
            updatePlan(plan.id, in: product.id) { plan in
                var skipped = PlanCritique(status: .skipped, critic: author, lens: kind, focuses: focuses)
                skipped.summary = "Not audited: no agent is installed"
                plan.critique = skipped
            }
            return
        }
        for (id, planID) in critiqueSessions where planID == plan.id {
            if let session = terminals.sessions.first(where: { $0.id == id }) { terminals.close(session) }
            critiqueSessions[id] = nil
        }
        updatePlan(plan.id, in: product.id) { $0.critique = PlanCritique(status: .running, critic: critic, lens: kind, focuses: focuses) }
        guard let latest = self.plan(plan.id, in: product.id), savePlanWorkspace(latest, checkout: checkout) else { return }
        let title = latest.name.count > 24 ? String(latest.name.prefix(23)) + "…" : latest.name
        let selected = terminals.selected
        let session = startSetupAgent(product, checkout: checkout, prompt: PlanCritiques.prompt(latest, product: product, kind: kind, focuses: focuses),
                                      title: "Plan audit: " + title, audit: "plan.critique", program: critic,
                                      model: chosen == critic ? criticModel : nil)
        if let session {
            critiqueSessions[session.id] = plan.id
            // The critic works in the background; the person stays on the terminal they were reading.
            if let selected, selected.id != session.id { terminals.select(selected) }
        }
        overseerNote("\(AgentCatalog.name(critic)) is auditing \u{201C}\(latest.name)\u{201D} in \(product.name) for \(PlanReviewFocus.names(focuses)).", product: product)
    }

    /// The running critic's terminal for a plan, if it is still open.
    func critiqueSession(for planID: UUID) -> TerminalSession? {
        guard let id = critiqueSessions.first(where: { $0.value == planID })?.key else { return nil }
        return terminals.sessions.first { $0.id == id && $0.isRunning }
    }

    /// Shows the critic's terminal, so the person can see what it is doing.
    func showCritique(_ plan: FeaturePlan) {
        guard let session = critiqueSession(for: plan.id) else { return }
        sheet = nil
        terminals.isVisible = true
        terminals.select(session)
    }

    /// Stops a running critique and closes its terminal. The plan can be critiqued again.
    func stopCritique(_ plan: FeaturePlan, in product: Product) {
        guard !product.isDemo, plan.critique?.status == .running else { return }
        endCritique(product, plan: plan, status: .skipped, summary: "Stopped by you. Audit the plan again to start over.", findings: nil)
    }

    private func checkCritiques(_ now: Date) {
        for product in activeProducts where !product.isDemo {
            for plan in product.plans ?? [] {
                guard let critique = plan.critique, critique.status == .running else { continue }
                var found: PlanCritiques.Outcome = .none
                for checkout in product.checkouts {
                    found = PlanCritiques.read(plan, folder: checkout.path, since: critique.started, focuses: critique.focusList)
                    if case .none = found { continue }
                    break
                }
                let session = critiqueSessions.first { $0.value == plan.id }
                let live = session.flatMap { entry in terminals.sessions.first { $0.id == entry.key } }
                let age = now.timeIntervalSince(critique.started)
                switch found {
                case .critique(let summary, let findings):
                    endCritique(product, plan: plan, status: .done, summary: summary, findings: findings)
                case .problem(let why):
                    endCritique(product, plan: plan, status: .skipped, summary: "Audit not used: " + why, findings: nil)
                case .none:
                    // No terminal on record means ForgeDeck restarted since it began: nothing will write the file.
                    let orphaned = session == nil && !Runtime.isAutomated
                    let ended = (orphaned || live == nil || live?.isRunning == false) && age > 20
                    if ended || age > PlanCritiques.timeout {
                        let why = orphaned ? "its terminal closed when \(Brand.name) quit" : age > PlanCritiques.timeout ? "it wrote nothing in 30 minutes" : "it stopped without writing one"
                        endCritique(product, plan: plan, status: .skipped,
                                    summary: "Not audited: \(AgentCatalog.name(critique.critic)) \(why). Audit the plan again to start over.", findings: nil)
                    }
                }
            }
        }
    }

    private func endCritique(_ product: Product, plan: FeaturePlan, status: PlanCritique.Status, summary: String?, findings: [PlanCritique.Finding]?) {
        updatePlan(plan.id, in: product.id) { plan in
            plan.critique?.status = status
            plan.critique?.summary = summary
            plan.critique?.findings = findings
        }
        for (id, planID) in critiqueSessions where planID == plan.id {
            if let session = terminals.sessions.first(where: { $0.id == id }) { terminals.close(session) }
            critiqueSessions[id] = nil
        }
        guard let critique = self.plan(plan.id, in: product.id)?.critique else { return }
        record("plan.critique.done", product: product, detail: "result=\(status.rawValue) findings=\(findings?.count ?? 0) lens=\(critique.lens)")
        overseerNote("Plan audit of \u{201C}\(plan.name)\u{201D} in \(product.name): \(critique.line).", product: product)
        if status == .done, !(findings ?? []).isEmpty { show("\(critique.line) in \u{201C}\(plan.name)\u{201D}. See the plan before you approve it.") }
    }

    /// Makes an accepted finding's edit to the plan (a new step where the auditor placed it, an edited step, or a
    /// removed one) and marks it used. A note goes into the note sent with Approve; the sheet adds it, then marks it.
    @discardableResult
    func acceptCritique(_ plan: FeaturePlan, finding index: Int, in product: Product) -> Bool {
        guard !product.isDemo, let current = self.plan(plan.id, in: product.id),
              let findings = current.critique?.findings, findings.indices.contains(index), findings[index].used != true else { return false }
        let finding = findings[index]
        guard finding.change != .note else { return false }
        switch PlanCritiques.apply(finding, to: current) {
        case .failure(let problem):
            show(problem.message, isError: true)
            return false
        case .success(let edited):
            savePlanEdit(edited, in: product, audit: "plan.critique.\(finding.change.rawValue)")
            markCritique(plan, finding: index, in: product, audit: finding.change.rawValue)
            return true
        }
    }

    /// Marks a finding used: added to a note, or set aside.
    func markCritique(_ plan: FeaturePlan, finding index: Int, in product: Product, audit: String) {
        guard !product.isDemo else { return }
        updatePlan(plan.id, in: product.id) { plan in
            guard let count = plan.critique?.findings?.count, index < count else { return }
            plan.critique?.findings?[index].used = true
        }
        record("plan.critique.use", product: product, detail: "as=\(audit)")
    }

    // MARK: The board and the status file

    var agentBoard: [AgentBoardRow] {
        if let boardSample { return boardSample }
        var rows: [AgentBoardRow] = []
        for (id, run) in taskRuns {
            guard let product = product(run.productID), let plan = plan(run.planID, in: product.id),
                  let step = plan.steps.first(where: { $0.id == run.stepID }) else { continue }
            let status = agentStates[id] ?? AgentStatus(state: .working, since: run.started)
            rows.append(AgentBoardRow(id: id.uuidString, productID: product.id, productName: product.name, planID: plan.id, planName: plan.name, stepID: step.id,
                                      stepTitle: step.shownTitle, program: run.program, state: status.state, since: status.since,
                                      left: AgentHeadroom.left(run.program, usage: usage, now: now), sessionID: id, suggestion: overseerSuggestions[id]))
        }
        for (id, review) in reviewSessions {
            guard let session = terminals.sessions.first(where: { $0.id == id }), let product = product(review.productID),
                  let plan = plan(review.planID, in: product.id), let step = plan.steps.first(where: { $0.id == review.stepID }) else { continue }
            rows.append(AgentBoardRow(id: id.uuidString, productID: product.id, productName: product.name, planID: plan.id, planName: plan.name, stepID: step.id,
                                      stepTitle: "Review of " + step.shownTitle, program: review.reviewer,
                                      state: session.isRunning ? .working : .stopped("The review session ended"), since: session.startedAt,
                                      left: AgentHeadroom.left(review.reviewer, usage: usage, now: now), sessionID: id, isReview: true))
        }
        for (id, program) in agentSessions {
            guard let session = terminals.sessions.first(where: { $0.id == id }) else { continue }
            let owner = session.productID.flatMap { self.product($0) }
            let status = agentStates[id] ?? AgentStatus(state: .working, since: session.startedAt)
            // "Claude Code · Wild Islands" reads as "Claude Code" next to the product's name.
            let suffix = owner.map { " · " + $0.name } ?? ""
            let title = !suffix.isEmpty && session.title.hasSuffix(suffix) ? String(session.title.dropLast(suffix.count)) : session.title
            rows.append(AgentBoardRow(id: id.uuidString, productID: owner?.id, productName: owner?.name ?? title, planName: "", stepID: "",
                                      stepTitle: owner == nil ? "" : title, program: program, state: status.state, since: status.since,
                                      left: AgentHeadroom.left(program, usage: usage, now: now), sessionID: id, isDemo: owner?.isDemo == true, isSession: true))
        }
        for product in activeProducts where !product.isDemo {
            for plan in product.plans ?? [] where plan.phase == .executing && !taskRuns.values.contains(where: { $0.planID == plan.id }) {
                guard let step = plan.chosenSteps.first(where: { !$0.isDone }), let until = step.waitUntil else { continue }
                let program = step.agent ?? portfolio.agentProgram(for: product)
                rows.append(AgentBoardRow(id: "wait-\(plan.id)", productID: product.id, productName: product.name, planID: plan.id, planName: plan.name, stepID: step.id,
                                          stepTitle: step.shownTitle, program: program, state: .outOfUsage(resetsAt: until), since: now,
                                          left: AgentHeadroom.left(program, usage: usage, now: now)))
            }
        }
        return rows.sorted { ($0.rank, $0.since) < ($1.rank, $1.since) }
    }

    private func writeOverseerStatus(_ now: Date) {
        guard !Runtime.isSnapshot else { return }
        let rows = agentBoard.map { row in
            OverseerStatus.Row(product: row.productName, slug: row.productID.flatMap(product)?.slug ?? "", plan: row.planName,
                               task: row.isSession ? row.stepTitle : "\(row.stepID) — \(row.stepTitle)",
                               agent: row.program, state: row.state.title, detail: row.state.detail(now: now), since: row.since, agentLeft: row.left,
                               planID: row.planID, stepID: row.stepID.isEmpty ? nil : row.stepID,
                               isReview: row.isReview ? true : nil, isSession: row.isSession ? true : nil,
                               lastOutput: row.sessionID.flatMap { id in terminals.sessions.first { $0.id == id } }?.lastOutputAt)
        }
        let agents = AgentCatalog.installed().map(\.program)
        let usageRows = agents.map { OverseerStatus.Usage(agent: $0, left: AgentHeadroom.left($0, usage: usage, now: now),
                                                          resets: AgentHeadroom.nextReset($0, usage: usage, now: now)) }
        let settings = overseerSettings
        let queue = settings.queue.map { item in "\(product(item.productID)?.name ?? "?") › \(plan(item.planID, in: item.productID)?.name ?? "?")" }
        var status = OverseerStatus(written: .distantPast, rows: rows, usage: usageRows, queue: queue, queueStarts: settings.queueStartsAt,
                                    queueActive: settings.queueActive, recent: overseerLog.suffix(8).map(\.text))
        let data = try? JSONEncoder().encode(status)
        // Unchanged: write only once a minute, so the CLI can tell the app is alive.
        if data == lastStatusData, let written = OverseerStatus.read(store.location)?.written, now.timeIntervalSince(written) < 60 { return }
        lastStatusData = data
        status.written = now
        try? status.write(store.location)
    }
}
