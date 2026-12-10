import AppKit
import ForgeDeckKit
import Foundation

// Synchronous local Unix domain socket IPC for `forgedeck` CLI and `forgedeck mcp-server`.
// Every mutation runs on @MainActor through AppModel's existing methods so ForgeDeck.app remains
// the sole writer of portfolio.json and cache.json, and all security invariants stay enforced.

extension AppModel {
    func startIPCServer() {
        let server = IPCServer(location: store.location) { [weak self] request in
            await MainActor.run {
                guard let self else { return IPCResponse.failure("ForgeDeck is shutting down.") }
                return self.dispatchIPC(request)
            }
        }
        do {
            try server.start()
            ipcServer = server
        } catch {
            // Non-fatal: CLI/MCP will fall back to file reads and inbox queues.
            record("ipc.start", detail: "error=\(error.localizedDescription)", outcome: "failed")
        }
    }

    func stopIPCServer() {
        ipcServer?.stop()
        ipcServer = nil
    }

    /// Dispatches one IPC request on the main actor. Uses a Task wrapper for async operations via `handleIPC`.
    private func dispatchIPC(_ request: IPCRequest) -> IPCResponse {
        // Synchronous fast-path for all methods that don't need to await.
        let p = request.params ?? [:]
        let source = request.source ?? "cli"
        let from = source == "remote" ? "a remote session" : source == "mcp" ? "MCP" : "the command line"

        switch request.method {
        case "ping":
            return .success(data: .object([
                "running": .bool(true),
                "version": .string(CLI.version),
                "products": .int(activeProducts.count),
                "terminals": .int(terminals.sessions.count),
            ]))

        // MARK: Terminals

        case "terminal.list":
            let filterProduct = p["product"]?.stringValue.flatMap(findProduct)
            if p["product"] != nil, filterProduct == nil {
                return .failure("No product \"\(p["product"]?.stringValue ?? "")\".")
            }
            let list = terminals.sessions.filter { session in
                guard let filterProduct else { return true }
                return session.productID == filterProduct.id
            }
            let rows: [JSONValue] = list.map { session in
                let owner = session.productID.flatMap { self.product($0) }
                let taskRun = taskRuns[session.id]
                let needsPerson = session.isRunning && agentStates[session.id]?.state.needsPerson == true
                let prompt = needsPerson ? AgentPrompt.read(session.text) : nil
                let stateLabel: String
                let exitCode: JSONValue
                switch session.state {
                case .running:
                    stateLabel = agentStates[session.id]?.state.title ?? "running"
                    exitCode = .null
                case .exited(let code):
                    stateLabel = "exited"
                    exitCode = code.map { .int(Int($0)) } ?? .null
                case .failed(let why):
                    stateLabel = "failed: \(why)"
                    exitCode = .null
                }
                return .object([
                    "id": .string(session.id.uuidString),
                    "shortID": .string(String(session.id.uuidString.prefix(8)).lowercased()),
                    "title": .string(session.title),
                    "kind": .string(session.launch.kind.rawValue),
                    "productSlug": owner.map { .string($0.slug) } ?? .null,
                    "productName": owner.map { .string($0.name) } ?? .null,
                    "directory": .string(session.directory),
                    "isRunning": .bool(session.isRunning),
                    "isBusy": .bool(session.isBusy),
                    "isPaused": .bool(pausedTasks.contains(session.id)),
                    "activity": .string(session.activity),
                    "foreground": session.foreground.map(JSONValue.string) ?? .null,
                    "state": .string(stateLabel),
                    "exitCode": exitCode,
                    "startedAt": .string(ISO8601DateFormatter().string(from: session.startedAt)),
                    "planID": taskRun.map { .string($0.planID.uuidString) } ?? .null,
                    "stepID": taskRun.map { .string($0.stepID) } ?? .null,
                    "needsPerson": .bool(needsPerson),
                    "prompt": prompt?.jsonValue ?? .null,
                    "isForgeRemote": .bool(session.id == remoteSessionID),
                ])
            }
            return .success(data: .array(rows))

        case "terminal.tail":
            let linesCount = min(400, max(1, p["lines"]?.intValue ?? 60))
            guard let session = resolveTerminal(sessionRef: p["session"]?.stringValue, productRef: p["product"]?.stringValue) else {
                return .failure("No matching terminal session found.")
            }
            let stripped = Toolbox.stripANSI(session.text)
            let allLines = stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            let tail = Array(allLines.suffix(linesCount))
            let owner = session.productID.flatMap { self.product($0) }
            return .success(data: .object([
                "id": .string(session.id.uuidString),
                "title": .string(session.title),
                "productSlug": owner.map { .string($0.slug) } ?? .null,
                "isRunning": .bool(session.isRunning),
                "activity": .string(session.activity),
                "state": .string(agentStates[session.id]?.state.title ?? (session.isRunning ? "running" : "ended")),
                "lines": .array(tail.map(JSONValue.string)),
                "text": .string(tail.joined(separator: "\n")),
            ]))

        case "terminal.send":
            guard let session = resolveTerminal(sessionRef: p["session"]?.stringValue, productRef: p["product"]?.stringValue) else {
                return .failure("No matching terminal session found.")
            }
            guard session.isRunning else {
                return .failure("Terminal \"\(session.title)\" is no longer running.")
            }
            let key = p["key"]?.stringValue?.lowercased()
            let text = p["text"]?.stringValue
            if let key {
                switch key {
                case "esc", "escape":
                    session.send("\u{1b}")
                case "ctrl-c", "ctrlc", "sigint":
                    session.send("\u{03}")
                case "enter", "return":
                    session.send("\r")
                default:
                    return .failure("Unknown key \"\(key)\". Use esc, ctrl-c, or enter.")
                }
                let owner = session.productID.flatMap { self.product($0) }
                record("terminal.send", product: owner, detail: "key=\(key) source=\(source)")
                return .success("Sent \(key) to \(session.title).")
            }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Provide text or key (esc, ctrl-c, enter).")
            }
            guard text.count <= 4_000 else {
                return .failure("Text must be 4,000 characters or fewer.")
            }
            if Redactor.looksLikeSecret(text) {
                return .failure("Refused: text looks like it contains a secret. Use the Secrets Vault.")
            }
            let clean = text.replacingOccurrences(of: "\n", with: " ")
            session.view.pasteText(clean)
            if p["enter"]?.boolValue ?? true {
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    session.send("\r")
                }
            }
            let owner = session.productID.flatMap { self.product($0) }
            record("terminal.send", product: owner, detail: "chars=\(clean.count) source=\(source)")
            overseerNote("Sent input to \u{201C}\(session.title)\u{201D} from \(from).", product: owner)
            return .success("Sent input to \(session.title).")

        case "terminal.reply":
            return replyToAgent(p, source: source, from: from)

        case "terminal.close":
            guard let session = resolveTerminal(sessionRef: p["session"]?.stringValue, productRef: p["product"]?.stringValue) else {
                return .failure("No matching terminal session found.")
            }
            guard session.id != remoteSessionID else {
                return .failure("Refused: cannot close the active Forge Remote session from itself.")
            }
            let title = session.title
            let owner = session.productID.flatMap { self.product($0) }
            terminals.close(session)
            record("terminal.close", product: owner, detail: "title=\(title) source=\(source)")
            return .success("Closed terminal \"\(title)\".")

        // MARK: Plan Control

        case "plan.approve":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready]) else {
                return .failure("\(product.name) has no matching plan ready to approve.")
            }
            guard plan.phase == .ready else {
                return .failure("Plan \"\(plan.name)\" is \(plan.phase.rawValue), not ready to approve.")
            }
            let skipped = Set(p["skip"]?.stringArrayValue ?? [])
            if let autoContinue = p["autoContinue"]?.boolValue {
                setAutoContinue(plan, autoContinue, in: product)
            }
            if let review = p["review"]?.boolValue {
                setPlanReview(plan, review, in: product)
            }
            let note = p["note"]?.stringValue ?? ""
            var answers: [String: String] = [:]
            for case let (key, .string(text)) in p["answers"]?.objectValue ?? [:] { answers[key] = text }
            let unknown = FeaturePlans.unknownAnswers(answers, in: plan)
            guard unknown.isEmpty else {
                return .failure("Plan \"\(plan.name)\" has no question \(unknown.joined(separator: ", ")). `\(Brand.cliName) plan show` numbers them.")
            }
            if answers.values.contains(where: Redactor.looksLikeSecret) {
                return .failure("Refused: an answer looks like it contains a secret. Use the Secrets Vault.")
            }
            let existingNotes = Dictionary(uniqueKeysWithValues: plan.steps.compactMap { step in step.note.map { (step.id, $0) } })
            executePlan(plan.id, in: product, skipped: skipped, notes: existingNotes, note: note, answers: answers)
            record("plan.approve", product: product, detail: "plan=\(plan.id.uuidString.prefix(8)) answers=\(answers.count) source=\(source)")
            return .success("Approved and started plan \"\(plan.name)\" in \(product.name).",
                            data: .object(["planID": .string(plan.id.uuidString), "name": .string(plan.name)]))

        case "plan.start_task":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no matching executing plan.")
            }
            guard plan.phase == .executing else {
                return .failure("Plan \"\(plan.name)\" is \(plan.phase.rawValue). Approve it first.")
            }
            let agent = p["agent"]?.stringValue
            if let agent, AgentCatalog.spec(agent) == nil {
                return .failure("Unknown agent \"\(agent)\".")
            }
            let inOpen = p["inOpenTerminal"]?.boolValue ?? false
            startNextPlanTask(plan, in: product, inOpenTerminal: inOpen, program: agent)
            record("plan.task.start", product: product, detail: "plan=\(plan.id.uuidString.prefix(8)) source=\(source)")
            return .success("Started next task of \"\(plan.name)\" in \(product.name).")

        case "plan.pause":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no executing plan to pause.")
            }
            guard runningTask(plan) != nil else {
                return .failure("No task of \"\(plan.name)\" is currently running.")
            }
            pauseTask(plan, in: product)
            return .success("Paused running task of \"\(plan.name)\" in \(product.name).")

        case "plan.resume":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no executing plan to resume.")
            }
            guard runningTask(plan) != nil else {
                return .failure("No task of \"\(plan.name)\" is currently running. Use restart instead.")
            }
            resumeTask(plan, in: product)
            return .success("Resumed task of \"\(plan.name)\" in \(product.name).")

        case "plan.restart":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no executing plan to restart.")
            }
            restartPlanTask(plan, in: product)
            return .success("Restarted current task of \"\(plan.name)\" in \(product.name).")

        case "plan.mark_done":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no matching executing plan.")
            }
            let stepID = p["step"]?.stringValue
            guard let step = stepID.flatMap({ id in plan.steps.first { $0.id == id } }) ?? plan.chosenSteps.first(where: { !$0.isDone }) else {
                return .failure("No matching unfinished step found in \"\(plan.name)\".")
            }
            markTaskDone(plan, step: step, in: product)
            return .success("Marked step \(step.id) (\"\(step.title)\") done in \"\(plan.name)\".")

        case "plan.send_back":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no matching executing plan.")
            }
            let stepID = p["step"]?.stringValue
            guard let step = stepID.flatMap({ id in plan.steps.first { $0.id == id } }) ?? plan.chosenSteps.first(where: { !$0.isDone }) else {
                return .failure("No matching step found in \"\(plan.name)\".")
            }
            sendBackFailedCheck(plan, step: step, in: product)
            return .success("Sent step \(step.id) back to its agent with check output.")

        case "plan.critique":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready]) else {
                return .failure("\(product.name) has no matching ready plan to audit.")
            }
            if p["stop"]?.boolValue == true {
                stopCritique(plan, in: product)
                return .success("Stopped plan audit for \"\(plan.name)\".")
            }
            let focuses = p["focuses"]?.stringArrayValue?.compactMap(PlanReviewFocus.init(rawValue:))
            let agent = p["agent"]?.stringValue
            startCritique(plan, in: product, focuses: focuses, critic: agent)
            return .success("Started plan audit for \"\(plan.name)\" in \(product.name).")

        case "plan.review":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .done]) else {
                return .failure("\(product.name) has no matching plan.")
            }
            let stepID = p["step"]?.stringValue
            guard let step = stepID.flatMap({ id in plan.steps.first { $0.id == id } })
                    ?? plan.steps.last(where: { reviewableReport(plan, step: $0, in: product) != nil }) else {
                return .failure("No finished step with a checkpoint to review in \"\(plan.name)\".")
            }
            reviewTask(plan, step: step, in: product)
            return .success("Started peer review of step \(step.id) in \"\(plan.name)\".")

        case "plan.set_auto_continue":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .ready]) else {
                return .failure("\(product.name) has no matching plan.")
            }
            let enabled = p["enabled"]?.boolValue ?? true
            setAutoContinue(plan, enabled, in: product)
            return .success("Set auto-continue=\(enabled) on \"\(plan.name)\".")

        case "plan.step.add":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready, .executing]) else {
                return .failure("\(product.name) has no matching editable plan.")
            }
            guard let title = p["title"]?.stringValue, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Provide a step title.")
            }
            let detail = p["detail"]?.stringValue ?? ""
            guard addPlanStep(plan, title: title, detail: detail, in: product) else {
                return .failure("Could not add step to \"\(plan.name)\".")
            }
            return .success("Added step \"\(title)\" to \"\(plan.name)\".")

        case "plan.step.edit":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready, .executing]) else {
                return .failure("\(product.name) has no matching editable plan.")
            }
            guard let stepID = p["step"]?.stringValue, let existing = plan.steps.first(where: { $0.id == stepID }) else {
                return .failure("Provide a valid step id.")
            }
            let title = p["title"]?.stringValue ?? existing.title
            let detail = p["detail"]?.stringValue ?? existing.detail ?? ""
            guard editPlanStep(plan, step: stepID, title: title, detail: detail, in: product) else {
                return .failure("Could not edit step \(stepID) in \"\(plan.name)\".")
            }
            return .success("Updated step \(stepID) in \"\(plan.name)\".")

        case "plan.step.remove":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready, .executing]) else {
                return .failure("\(product.name) has no matching editable plan.")
            }
            guard let stepID = p["step"]?.stringValue, plan.steps.contains(where: { $0.id == stepID }) else {
                return .failure("Provide a valid step id.")
            }
            guard plan.steps.count > 1 else { return .failure("Cannot remove the last remaining step.") }
            removePlanStep(plan, step: stepID, in: product)
            return .success("Removed step \(stepID) from \"\(plan.name)\".")

        case "plan.step.move":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready, .executing]) else {
                return .failure("\(product.name) has no matching editable plan.")
            }
            guard let stepID = p["step"]?.stringValue, plan.steps.contains(where: { $0.id == stepID }) else {
                return .failure("Provide a valid step id.")
            }
            let offset = p["offset"]?.intValue ?? 0
            guard offset != 0 else { return .failure("Provide a non-zero offset (e.g. -1 or 1).") }
            movePlanStep(plan, step: stepID, by: offset, in: product)
            return .success("Moved step \(stepID) by \(offset) in \"\(plan.name)\".")

        case "plan.critique.accept", "plan.critique.dismiss":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready]) else {
                return .failure("\(product.name) has no matching ready plan.")
            }
            guard let index = p["finding"]?.intValue else { return .failure("Provide 1-based finding index.") }
            let zeroBased = index - 1
            guard let findings = plan.critique?.findings, findings.indices.contains(zeroBased) else {
                return .failure("Finding #\(index) does not exist on \"\(plan.name)\".")
            }
            if request.method == "plan.critique.accept" {
                guard acceptCritique(plan, finding: zeroBased, in: product) else {
                    return .failure("Finding #\(index) could not be applied (already used or note-only).")
                }
                return .success("Accepted critique finding #\(index) on \"\(plan.name)\".")
            } else {
                markCritique(plan, finding: zeroBased, in: product, audit: "dismiss")
                return .success("Dismissed critique finding #\(index) on \"\(plan.name)\".")
            }

        case "plan.done":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .ready, .done]) else {
                return .failure("\(product.name) has no matching plan.")
            }
            let done = p["done"]?.boolValue ?? true
            setPlanDone(plan, done, in: product)
            return .success("Marked plan \"\(plan.name)\" \(done ? "done" : "open").")

        case "plan.delete":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.ready, .executing, .done]) else {
                return .failure("\(product.name) has no matching plan.")
            }
            let name = plan.name
            deletePlan(plan, from: product)
            return .success("Deleted plan \"\(name)\" from \(product.name).")

        case "plan.config":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .ready]) else {
                return .failure("\(product.name) has no matching plan.")
            }
            if let ac = p["autoContinue"]?.boolValue { setAutoContinue(plan, ac, in: product) }
            if let rev = p["review"]?.boolValue { setPlanReview(plan, rev, in: product) }
            if let onLimit = p["onLimit"]?.stringValue {
                setPlanOnLimit(plan, onLimit.isEmpty || onLimit == "default" ? nil : onLimit, in: product)
            }
            return .success("Updated settings for plan \"\(plan.name)\".")

        case "plan.fix_checkpoint":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing]) else {
                return .failure("\(product.name) has no executing plan.")
            }
            guard let problem = checkpointProblem(plan, in: product) else {
                return .failure("No unreadable checkpoint found for \"\(plan.name)\".")
            }
            askAgentToFixCheckpoint(plan, in: product, problem: problem)
            return .success("Asked the agent to fix task \(problem.task)'s checkpoint in \"\(plan.name)\".")

        // MARK: Git Sync & Skills

        case "git.fetch_all":
            fetchAllGit()
            return .success("Fetching all real Git repositories.")

        case "git.sync":
            if p["stop"]?.boolValue == true {
                stopGitSync()
                return .success("Stopped Git sync.")
            }
            let targets: [GitSyncTarget]
            if let slug = p["product"]?.stringValue {
                guard let product = requireRealProduct(slug) else { return .failure("Unknown or demo product.") }
                targets = product.checkouts.compactMap { GitSync.target(for: product, checkout: $0, cache: cache) }
                guard !targets.isEmpty else { return .failure("\(product.name) has no syncable Git repository (non-repos are skipped).") }
            } else {
                let skipCI = p["skipFailingCI"]?.boolValue ?? false
                targets = gitSyncCandidates.filter { !skipCI || !$0.ciFailing }
                guard !targets.isEmpty else { return .success("All real Git repositories are clean and up to date.") }
            }
            startGitSync(targets)
            return .success("Started syncing \(targets.count) Git repositor\(targets.count == 1 ? "y" : "ies") (non-repos skipped).")

        case "skills.suggest":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            suggestSkills(product, brief: p["brief"]?.stringValue)
            return .success("Started skill suggestion agent for \(product.name).")

        case "skills.toggle":
            guard let product = requireRealProduct(p["product"]?.stringValue) else { return .failure("Unknown or demo product.") }
            guard let skillID = p["skill"]?.stringValue, !skillID.isEmpty else { return .failure("Provide a skill id.") }
            let active = p["active"]?.boolValue ?? true
            setSkill(skillID, active: active, in: product)
            return .success("\(active ? "Enabled" : "Disabled") skill \"\(skillID)\" on \(product.name).")

        // MARK: Queue & Agent Switching

        case "queue.add":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .ready]),
                  OverseerQueue.isQueueable(plan) else {
                return .failure("\(product.name) has no plan ready to queue.")
            }
            queuePlan(plan, in: product)
            return .success("Queued \"\(plan.name)\" in \(product.name).")

        case "queue.remove":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            if let plan = resolvePlan(p["plan"]?.stringValue, in: product, preferredPhases: [.executing, .ready]) {
                unqueue(plan.id)
                return .success("Removed \"\(plan.name)\" from the queue.")
            }
            let queued = overseerSettings.queue.filter { $0.productID == product.id }
            guard !queued.isEmpty else { return .failure("\(product.name) has no queued plans.") }
            for item in queued { unqueue(item.planID) }
            return .success("Removed \(queued.count) queued plan\(queued.count == 1 ? "" : "s") for \(product.name).")

        case "queue.start":
            var at: Date?
            if let time = p["at"]?.stringValue {
                let parts = time.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
                    return .failure("Invalid time \"\(time)\". Use HH:MM, like 23:00.")
                }
                at = OverseerQueue.next(hour: parts[0], minute: parts[1], after: .now)
            }
            guard !overseerSettings.queue.isEmpty else { return .failure("The queue is empty.") }
            startQueue(at: at)
            return .success(at.map { "Queue scheduled for \($0.formatted(date: .omitted, time: .shortened))." } ?? "Queue started.")

        case "queue.stop":
            stopQueue()
            return .success("Stopped the queue.")

        case "task.switch_agent":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let agent = p["agent"]?.stringValue, AgentCatalog.spec(agent) != nil else {
                return .failure("Unknown agent. Known: \(AgentCatalog.all.map(\.program).joined(separator: ", ")).")
            }
            if let run = taskRuns.values.first(where: { $0.productID == product.id }) {
                Task { await self.handOff(run, to: agent, reason: "asked from \(from)") }
                return .success("Handing off task \(run.stepID) of \(product.name) to \(AgentCatalog.name(agent)).")
            } else if let plan = product.plans?.first(where: { $0.phase == .executing && $0.chosenSteps.contains { !$0.isDone } }) {
                startNextPlanTask(plan, in: product, program: agent)
                return .success("Started next task of \(product.name) with \(AgentCatalog.name(agent)).")
            }
            return .failure("\(product.name) has no running or executing plan task to switch.")

        case "agent.start":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard let checkout = checkout(for: product) else {
                return .failure("\(product.name) has no local checkout.")
            }
            let program = p["agent"]?.stringValue ?? portfolio.agentProgram(for: product)
            guard AgentCatalog.spec(program) != nil else {
                return .failure("Unknown agent \"\(program)\".")
            }
            if let prompt = p["prompt"]?.stringValue, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let title = p["title"]?.stringValue ?? "Remote Task"
                let session = startSetupAgent(product, checkout: checkout, prompt: prompt, title: title, audit: "agent.remote", program: program)
                guard let session else { return .failure("Could not start \(AgentCatalog.name(program)).") }
                return .success("Started \(AgentCatalog.name(program)) in \(product.name).",
                                data: .object(["sessionID": .string(session.id.uuidString)]))
            }
            openAgent(product, checkout: checkout)
            return .success("Opened \(AgentCatalog.name(program)) in \(product.name).")

        // MARK: Issues

        case "issue.done":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            let done = p["done"]?.boolValue ?? true
            let rawIDs = p["ids"]?.stringArrayValue ?? []
            guard !rawIDs.isEmpty else { return .failure("Provide at least one issue id.") }
            let matched = resolveIssues(rawIDs, in: product)
            guard !matched.isEmpty else { return .failure("No matching issues found in \(product.name).") }
            setIssuesDone(Set(matched.map(\.id)), done, in: product)
            record("issue.\(done ? "done" : "reopen")", product: product, detail: "count=\(matched.count) source=\(source)")
            return .success("Marked \(matched.count) issue\(matched.count == 1 ? "" : "s") \(done ? "done" : "open") in \(product.name).")

        case "issue.plan":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            let rawIDs = p["ids"]?.stringArrayValue ?? []
            guard !rawIDs.isEmpty else { return .failure("Provide at least one issue id.") }
            let matched = resolveIssues(rawIDs, in: product)
            guard !matched.isEmpty else { return .failure("No matching issues found in \(product.name).") }
            planIssues(matched, in: product)
            return .success("Started planning \(matched.count) issue\(matched.count == 1 ? "" : "s") in \(product.name).")

        // MARK: Approved Local Actions

        case "action.run":
            guard let product = requireRealProduct(p["product"]?.stringValue) else {
                return .failure("Unknown or demo product.")
            }
            guard !product.isArchived else { return .failure("\(product.name) is archived.") }
            guard let label = p["label"]?.stringValue, !label.isEmpty else {
                return .failure("Name the action label. Run `forgedeck actions list \(product.slug)`.")
            }
            guard let recipe = product.recipes.first(where: { $0.label.lowercased() == label.lowercased() })
                    ?? product.recipes.first(where: { $0.label.lowercased().contains(label.lowercased()) }) else {
                return .failure("No action matching \"\(label)\" in \(product.name).")
            }
            guard recipe.isApproved else {
                return .failure("Denied: \"\(recipe.label)\" is not approved yet. Approve it in ForgeDeck first.")
            }
            let environment = product.environment(id: recipe.environmentID)
            let isProduction = environment?.tier.isProduction == true || recipe.safety == .productionCritical
            guard recipe.executor == .local, recipe.safety < .remoteWrite, !isProduction else {
                return .failure("Denied: \"\(recipe.label)\" is a \(isProduction ? "production" : recipe.safety.rawValue) action and requires confirmation at the Mac.")
            }
            run(recipe, in: product)
            record("action.run.ipc", product: product, detail: "label=\(recipe.label) source=\(source)")
            return .success("Started approved local action \"\(recipe.label)\" in \(product.name).")

        // MARK: Alerts & Refresh

        case "alerts.ack":
            guard let id = p["id"]?.stringValue,
                  let incident = cache.incidents.first(where: { $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) }) else {
                return .failure("No matching incident found.")
            }
            acknowledge(incident)
            return .success("Acknowledged incident \"\(incident.title)\".")

        case "alerts.snooze":
            guard let id = p["id"]?.stringValue,
                  let incident = cache.incidents.first(where: { $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) }) else {
                return .failure("No matching incident found.")
            }
            let hours = max(0.5, min(168, p["hours"]?.doubleValue ?? 4))
            snooze(incident, hours: hours)
            return .success("Snoozed incident \"\(incident.title)\" for \(Int(hours))h.")

        case "refresh":
            if let slug = p["product"]?.stringValue {
                guard let product = requireRealProduct(slug) else { return .failure("Unknown or demo product.") }
                Task { await self.refresh(product, announce: false) }
                return .success("Refreshing \(product.name).")
            }
            Task { await self.refreshAll(announce: false) }
            return .success("Refreshing all active products.")

        // MARK: Notes & Groups

        case "notes.add":
            guard let text = p["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Provide note text.")
            }
            if let slug = p["product"]?.stringValue {
                guard let product = requireRealProduct(slug) else { return .failure("Unknown or demo product.") }
                notesProductID = product.id
            }
            guard addNote(text) else { return .failure("Could not add note. Select or name a real product.") }
            return .success("Added note to \(notesProduct?.name ?? "product")'s Issues.")

        case "groups.suggest":
            guard let map = p["groups"]?.objectValue else { return .failure("Provide a groups object mapping slug -> group.") }
            let stringMap = map.compactMapValues(\.stringValue)
            let req = OverseerInbox.Request(kind: .groups, groups: stringMap, source: source)
            if let problem = req.problem { return .failure(problem) }
            Task { await self.applyRequest(req) }
            return .success("Suggested sidebar groups for review in ForgeDeck.")

        default:
            return .failure("Unknown IPC method \"\(request.method)\".")
        }
    }

    // MARK: Helpers

    private func requireRealProduct(_ slug: String?) -> Product? {
        guard let slug, let product = findProduct(slug), !product.isDemo else { return nil }
        return product
    }

    private func resolvePlan(_ prefix: String?, in product: Product, preferredPhases: [FeaturePlan.Phase]) -> FeaturePlan? {
        let plans = product.plans ?? []
        if let prefix, !prefix.isEmpty {
            let lower = prefix.lowercased()
            let matches = plans.filter { $0.id.uuidString.lowercased().hasPrefix(lower) || $0.name.lowercased() == lower }
            if matches.count == 1 { return matches[0] }
            return nil
        }
        for phase in preferredPhases {
            if let found = plans.last(where: { $0.phase == phase }) { return found }
        }
        return nil
    }

    private func resolveTerminal(sessionRef: String?, productRef: String?) -> TerminalSession? {
        if let ref = sessionRef, !ref.isEmpty {
            let lower = ref.lowercased()
            let matches = terminals.sessions.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
            if matches.count == 1 { return matches[0] }
        }
        if let productRef, let product = findProduct(productRef) {
            // Prefer a running task session for the product, then any running agent session, then newest session.
            if let run = taskRuns.values.first(where: { $0.productID == product.id }),
               let session = terminals.sessions.first(where: { $0.id == run.sessionID }) {
                return session
            }
            let forProduct = terminals.sessions(for: product.id)
            return forProduct.last(where: \.isRunning) ?? forProduct.last
        }
        return nil
    }

    private func resolveIssues(_ refs: [String], in product: Product) -> [ProductIssue] {
        let all = product.issues ?? []
        var found: [ProductIssue] = []
        var seen = Set<UUID>()
        for ref in refs {
            let lower = ref.lowercased()
            let matches = all.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
            if matches.count == 1, seen.insert(matches[0].id).inserted {
                found.append(matches[0])
            }
        }
        return found
    }
}

// MARK: Answering an agent from away

extension AppModel {
    /// Answers the agent waiting in one terminal: a menu choice as its digit, anything else typed and sent with Return.
    /// `escape` presses Esc first, to leave a menu and type instead.
    func replyToAgent(_ p: [String: JSONValue], source: String, from: String) -> IPCResponse {
        let session: TerminalSession
        switch waitingTerminal(ref: p["session"]?.stringValue ?? p["product"]?.stringValue) {
        case .success(let found): session = found
        case .failure(let why): return .failure(why.description)
        }
        guard session.isRunning else { return .failure("Terminal \"\(session.title)\" is no longer running.") }
        guard session.id != remoteSessionID else { return .failure("Refused: that is the Forge Remote session itself.") }
        let owner = session.productID.flatMap { self.product($0) }
        let escape = p["escape"]?.boolValue == true
        let answer = (p["answer"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if escape { session.send("\u{1b}") }
        guard !answer.isEmpty else {
            guard escape else { return .failure("Give an answer.") }
            record("terminal.reply", product: owner, detail: "key=esc source=\(source)")
            return .success("Pressed esc in \(session.title).")
        }
        guard answer.count <= 4_000 else { return .failure("Answers must be 4,000 characters or fewer.") }
        if Redactor.looksLikeSecret(answer) { return .failure("Refused: the answer looks like it contains a secret. Use the Secrets Vault.") }

        // After Esc the menu is gone, so the answer is typed.
        let prompt = escape ? AgentPrompt(question: "") : (AgentPrompt.read(session.text) ?? AgentPrompt(question: ""))
        let reply: AgentPrompt.Reply
        do { reply = try prompt.reply(to: answer) } catch { return .failure(String(describing: error)) }

        let message: String
        switch reply {
        case .key(let key):
            session.send(key)
            let label = prompt.choices.first { String($0.number) == key }?.label ?? ""
            message = "Chose \(key). \(label) in \(session.title)."
            record("terminal.reply", product: owner, detail: "choice=\(key) source=\(source)")
        case .text(let text):
            let clean = text.replacingOccurrences(of: "\n", with: " ")
            Task {
                if escape { try? await Task.sleep(for: .milliseconds(300)) }
                session.view.pasteText(clean)
                try? await Task.sleep(for: .milliseconds(300))
                session.send("\r")
            }
            message = "Sent your answer to \(session.title)."
            record("terminal.reply", product: owner, detail: "chars=\(clean.count) source=\(source)")
        }
        overseerNote("Answered \u{201C}\(session.title)\u{201D} from \(from).", product: owner)
        return .success(message, data: .object([
            "session": .string(String(session.id.uuidString.prefix(8)).lowercased()),
            "title": .string(session.title),
            "question": .string(prompt.question),
        ]))
    }

    struct ReplyTargetError: Error, CustomStringConvertible { var description: String }

    /// The terminal a reply goes to: a session id prefix, or the one terminal of a product that waits on the person.
    /// Two waiting terminals in one product is a question back, never a guess.
    func waitingTerminal(ref: String?) -> Result<TerminalSession, ReplyTargetError> {
        guard let ref = ref?.trimmingCharacters(in: .whitespaces), !ref.isEmpty else {
            return .failure(ReplyTargetError(description: "Name a terminal id or a product."))
        }
        let lower = ref.lowercased()
        let byID = terminals.sessions.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
        if byID.count == 1 { return .success(byID[0]) }
        guard let product = findProduct(ref) else {
            return .failure(ReplyTargetError(description: "No terminal or product matches \"\(ref)\". Run `\(Brand.cliName) attention`."))
        }
        let running = terminals.sessions(for: product.id).filter { $0.isRunning && $0.id != remoteSessionID }
        let waiting = running.filter { agentStates[$0.id]?.state.needsPerson == true }
        let asking = waiting.filter { if case .waitingOnYou = agentStates[$0.id]?.state { true } else { false } }
        for group in [asking, waiting] where !group.isEmpty {
            guard group.count == 1 else {
                let list = group.map { "\($0.id.uuidString.prefix(8).lowercased()) (\($0.title))" }.joined(separator: ", ")
                return .failure(ReplyTargetError(description: "\(group.count) terminals of \(product.name) wait on you: \(list). Reply to one by its id."))
            }
            return .success(group[0])
        }
        if running.count == 1 { return .success(running[0]) }
        return .failure(ReplyTargetError(description: running.isEmpty
            ? "\(product.name) has no running terminal."
            : "No terminal of \(product.name) is waiting on you. Run `\(Brand.cliName) terminal list \(product.slug)` and reply by id."))
    }
}
