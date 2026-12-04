import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct OverseerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func window(_ name: String, used: Double, minutes: Int = 300, resetsIn: TimeInterval = 3_600) -> UsageWindow {
        UsageWindow(name: name, usedPercent: used, windowMinutes: minutes, resetsAt: now.addingTimeInterval(resetsIn), observedAt: now)
    }

    func usage(_ tool: String, _ windows: [UsageWindow]) -> ToolUsage {
        ToolUsage(tool: tool, source: .reportedByTool, windows: windows, note: "")
    }

    // MARK: Why a session stopped

    @Test func aLimitMessageAtTheEndOfAQuietSessionIsOutOfUsage() {
        let tail = "Edited 3 files\n■ You've hit your usage limit. Upgrade to Pro or try again at 3:05 PM.\n› "
        let state = StopClassifier.classify(SessionObservation(isRunning: true, tail: tail, idleSeconds: 120), now: now)
        guard case .outOfUsage(let reset) = state else { Issue.record("got \(state)"); return }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: reset ?? now)
        #expect(parts.hour == 15 && parts.minute == 5 && (reset ?? now) > now)
    }

    @Test func aBusySessionIsWorkingEvenWithALimitLine() {
        // Still printing: the limit line may be the agent writing about limits.
        let state = StopClassifier.classify(SessionObservation(isRunning: true, tail: "Claude usage limit reached", idleSeconds: 3), now: now)
        #expect(state == .working)
    }

    @Test func writingARateLimiterIsNotALimit() {
        let tail = "Added a rate limit of 10 requests per minute to RemoteGuard.luau\nAll tests pass."
        let state = StopClassifier.classify(SessionObservation(isRunning: true, tail: tail, idleSeconds: 300), now: now)
        #expect(state == .idle)
    }

    @Test func aLimitLineScrolledFarUpIsHistory() {
        let tail = "You've hit your usage limit.\n" + (1...30).map { "line \($0) of new work" }.joined(separator: "\n")
        #expect(StopClassifier.classify(SessionObservation(isRunning: true, tail: tail, idleSeconds: 300), now: now) == .idle)
    }

    @Test func theCheckpointWinsOverTheTerminal() {
        let base = SessionObservation(isRunning: true, tail: "usage limit reached", idleSeconds: 300)
        var done = base; done.checkpoint = .completed
        var blocked = base; blocked.checkpoint = .blocked; blocked.checkpointNext = "Play test the jump on a phone"
        #expect(StopClassifier.classify(done, now: now) == .completed)
        #expect(StopClassifier.classify(blocked, now: now) == .blocked("Play test the jump on a phone"))
    }

    @Test func aQuestionAtThePromptIsWaitingOnYou() {
        let tail = "I found two DataStore modules.\nShould I merge PlayerData into SaveService?\n> "
        let state = StopClassifier.classify(SessionObservation(isRunning: true, tail: tail, idleSeconds: 90), now: now)
        #expect(state == .waitingOnYou("Should I merge PlayerData into SaveService?"))
        #expect(state.needsPerson && state.title == "Waiting on you")
    }

    @Test func anExhaustedWindowExplainsAQuietSession() {
        let o = SessionObservation(isRunning: true, tail: "Thinking…", idleSeconds: 200, windows: [window("5-hour window", used: 100, resetsIn: 1_800)])
        #expect(StopClassifier.classify(o, now: now) == .outOfUsage(resetsAt: now.addingTimeInterval(1_800)))
    }

    @Test func anExitWithoutAReportIsStopped() {
        let state = StopClassifier.classify(SessionObservation(isRunning: false, exitCode: 1, tail: "panic", idleSeconds: 0), now: now)
        #expect(state == .stopped("The agent exited with code 1 without a report"))
    }

    @Test func resetTimesAreReadInTheShapesAgentsPrintThem() {
        let cal = Calendar.current
        func hm(_ line: String) -> [Int]? {
            StopClassifier.resetTime(in: line, now: now).map { let c = cal.dateComponents([.hour, .minute], from: $0); return [c.hour!, c.minute!] }
        }
        #expect(hm("5-hour limit reached ∙ resets 5pm") == [17, 0])
        #expect(hm("Your limit will reset at 12am") == [0, 0])
        #expect(hm("try again at 15:05") == [15, 5])
        #expect(hm("resets 5") == nil)
        #expect(hm("no time here") == nil)
        let reset = StopClassifier.resetTime(in: "resets 5pm", now: now)!
        #expect(reset > now && reset.timeIntervalSince(now) <= 86_400)
    }

    // MARK: Who has usage left

    @Test func theFirstAgentInOrderWithEnoughLeftIsPicked() {
        let all = [usage("Codex", [window("5h", used: 100)]),
                   usage("Claude Code", [window("5h", used: 85), window("weekly", used: 10, minutes: 10_080)]),
                   usage(AgyLimitCheck.toolName, [window("Gemini · Weekly", used: 30, minutes: 10_080)])]
        let pick = AgentHeadroom.pick(order: ["codex", "claude", "agy"], excluding: ["codex"], installed: ["codex", "claude", "agy"],
                                      usage: all, minimumLeft: 20, now: now)
        #expect(pick?.program == "agy" && pick?.left == 70, "Claude has only 15% in its 5-hour window")
        #expect(AgentHeadroom.left("claude", usage: all, now: now) == 15)
    }

    @Test func agentsThatReportNoLimitsComeLast() {
        let all = [usage("Claude Code", [window("5h", used: 50)])]
        let pick = AgentHeadroom.pick(order: ["gemini", "claude"], excluding: [], installed: ["gemini", "claude"], usage: all, minimumLeft: 20, now: now)
        #expect(pick?.program == "claude")
        let none = AgentHeadroom.pick(order: ["gemini", "claude"], excluding: ["claude"], installed: ["gemini", "claude"], usage: all, minimumLeft: 20, now: now)
        #expect(none?.program == "gemini" && none?.left == nil)
        #expect(AgentHeadroom.pick(order: ["gemini"], excluding: [], installed: [], usage: all, minimumLeft: 20, now: now) == nil, "not installed")
    }

    @Test func aWindowThatResetIsFullAgain() {
        let all = [usage("Codex", [window("5h", used: 100, resetsIn: -60)])]
        #expect(AgentHeadroom.left("codex", usage: all, now: now) == 100)
    }

    // MARK: What to do about it

    @Test func switchingIsTheDefaultAndWaitingIsTheFallback() {
        let settings = OverseerSettings()
        #expect(settings.limitAction == .switchAgent)
        let codexOut = [usage("Codex", [window("5h", used: 100, resetsIn: 7_200)]), usage(AgyLimitCheck.toolName, [window("w", used: 10, minutes: 10_080)])]
        let decision = Failover.decide(action: .switchAgent, current: "codex", resetsAt: nil, switches: 0, settings: settings,
                                       installed: ["codex", "agy"], usage: codexOut, now: now)
        #expect(decision == .switchTo(AgentHeadroom.Choice(program: "agy", left: 90, reason: "Antigravity (agy) has 90% left")))
        // Nobody else installed: wait for Codex's reset.
        let wait = Failover.decide(action: .switchAgent, current: "codex", resetsAt: nil, switches: 0, settings: settings,
                                   installed: ["codex"], usage: codexOut, now: now)
        #expect(wait == .waitUntil(now.addingTimeInterval(7_200), program: "codex"))
    }

    @Test func aTaskMovesAtMostTheAllowedNumberOfTimes() {
        let decision = Failover.decide(action: .switchAgent, current: "agy", resetsAt: nil, switches: 2, settings: OverseerSettings(),
                                       installed: ["claude", "agy"], usage: [], now: now)
        guard case .ask(let why) = decision else { Issue.record("got \(decision)"); return }
        #expect(why.contains("2 times"))
    }

    @Test func waitAndAskAreHonored() {
        let reset = now.addingTimeInterval(600)
        #expect(Failover.decide(action: .wait, current: "codex", resetsAt: reset, switches: 0, settings: OverseerSettings(),
                                installed: ["codex", "claude"], usage: [], now: now) == .waitUntil(reset, program: "codex"))
        guard case .ask = Failover.decide(action: .wait, current: "codex", resetsAt: nil, switches: 0, settings: OverseerSettings(),
                                          installed: ["codex"], usage: [], now: now) else { Issue.record("no reset: ask"); return }
        guard case .ask = Failover.decide(action: .ask, current: "codex", resetsAt: reset, switches: 0, settings: OverseerSettings(),
                                          installed: ["codex", "claude"], usage: [], now: now) else { Issue.record("ask"); return }
    }

    @Test func settingsFromAnOlderBuildLoadWithDefaults() throws {
        let decoded = try JSONDecoder().decode(OverseerSettings.self, from: Data(#"{"onLimit":"wait","maxSwitches":99}"#.utf8))
        #expect(decoded.limitAction == .wait && decoded.maxSwitches == 5 && !decoded.reviewTasks && decoded.forgeMasterModel == "haiku")
        var settings = OverseerSettings()
        settings.failoverOrder = ["agy", "nonsense"]
        #expect(settings.order.first == "agy" && !settings.order.contains("nonsense") && settings.order.contains("claude"))
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(AppSettings()))
        #expect(old.overseer == nil && old.overseerSettings.limitAction == .switchAgent)
    }

    // MARK: Checking a finished task

    @Test func aFinishedTaskIsCheckedThenReviewedThenCounted() {
        let run = UUID()
        #expect(TaskGate.next(nil, run: run, verify: true, review: true) == .verify)
        var gate = TaskGate(run: run)
        gate.verify = .running
        #expect(TaskGate.next(gate, run: run, verify: true, review: true) == .wait)
        gate.verify = .failed
        #expect(TaskGate.next(gate, run: run, verify: true, review: true) == .verifyFailed)
        gate.verify = .passed
        #expect(TaskGate.next(gate, run: run, verify: true, review: true) == .review)
        gate.review = .passed
        #expect(TaskGate.next(gate, run: run, verify: true, review: true) == .count)
        // A new run starts over.
        #expect(TaskGate.next(gate, run: UUID(), verify: true, review: false) == .verify)
        #expect(TaskGate.next(nil, run: run, verify: false, review: false) == .count)
    }

    @Test func theCheckCommandIsChosenOrGuessedFromApprovedLocalActions() {
        var product = Product(name: "Shop")
        var test = ActionRecipe(); test.label = "Run Tests"; test.executable = "swift"; test.arguments = ["test"]; test.isApproved = true
        var deploy = ActionRecipe(); deploy.label = "Deploy check"; deploy.executable = "fly"; deploy.isApproved = true; deploy.safety = .remoteWrite
        var latest = ActionRecipe(); latest.label = "Contest builder"; latest.executable = "make"; latest.isApproved = true
        product.recipes = [deploy, latest, test]
        #expect(TaskCheck.recipe(for: product)?.label == "Run Tests", "a word, not a substring; never a remote write")
        product.checkRecipeID = latest.id
        #expect(TaskCheck.recipe(for: product)?.label == "Contest builder")
        test.isApproved = false
        product.recipes = [test]
        product.checkRecipeID = nil
        #expect(TaskCheck.recipe(for: product) == nil, "only approved actions run")
    }

    @Test func aCheckRunsEachStepAndStopsAtTheFirstFailure() async {
        var recipe = ActionRecipe()
        recipe.label = "Check"
        recipe.setSteps([["git", "--version"], ["git", "nope"], ["git", "status"]])
        let runner = FakeRunner { request in
            request.arguments == ["nope"] ? ProcessResult(exitCode: 1, stderr: "error: token ghp_0123456789abcdefghijklmnopqrstuvwxyzAB failed") : ProcessResult(exitCode: 0, stdout: "ok")
        }
        let result = await TaskCheck.run(recipe, checkout: NSTemporaryDirectory(), runner: runner)
        #expect(!result.passed && result.summary == "Check failed with exit code 1" && runner.requests.count == 2)
        #expect(!result.tail.contains("ghp_0123456789"), "tokens are masked before an agent sees the output")
        #expect(TaskCheck.fixNote(result).contains("not done until it passes"))
    }

    // MARK: Handoff

    @Test func aHandoffCommitsTheWorkOnAPlanBranchAndLeavesSecretsOut() async throws {
        let dir = try makeTempDir("handoff")
        defer { removeTemp(dir) }
        let repo = try TestRepo.create(at: dir.appending(path: "repo"))
        try "changed\n".write(to: repo.url.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.url.appending(path: "Feature.swift"), atomically: true, encoding: .utf8)
        try "TOKEN=1\n".write(to: repo.url.appending(path: ".env.local"), atomically: true, encoding: .utf8)
        var plan = FeaturePlan(request: "Add the shop screen")
        plan.title = "Add the shop screen"
        let outcome = await HandoffGit().wipCommit(repo.path, plan: plan, message: "WIP: handoff")
        guard case .committed(let sha, let branch, let leftOut) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(branch == HandoffGit.planBranch(plan) && branch.hasPrefix("forgedeck/add-the-shop-screen-"))
        #expect(leftOut == [".env.local"])
        #expect(try repo.head() == sha)
        let files = try git(["show", "--name-only", "--format=", sha], in: repo.url)
        #expect(files.contains("Feature.swift") && files.contains("README.md") && !files.contains(".env"))
        #expect(try git(["rev-parse", "main"], in: repo.url).trimmed != sha, "main is untouched")
        #expect(GitHead.read(repo.path) == sha, "HEAD is read from the files, through the branch ref")
        try git(["pack-refs", "--all"], in: repo.url)
        #expect(GitHead.read(repo.path) == sha, "and from packed refs")
        // Nothing left to commit: the same branch, no new commit.
        #expect(await HandoffGit().wipCommit(repo.path, plan: plan, message: "WIP") == .clean(branch: branch))
    }

    @Test func theHandoffNoteNamesTheCommitAndTheCheckpoint() {
        let note = Handoff.note(from: "codex", to: "agy", reason: "usage limit", outcome: .committed(sha: "0123456789abcdef", branch: "forgedeck/x", leftOut: []),
                                checkpointAge: 840)
        #expect(note.contains("Codex stopped") && note.contains("You are Antigravity (agy)") && note.contains("git show --stat 0123456789ab"))
        #expect(note.contains("14 minutes old") && note.contains("don't redo it"))
        #expect(Handoff.note(from: "codex", to: "claude", reason: "r", outcome: nil, checkpointAge: nil).contains("no checkpoint"))
    }

    @Test func privateAndLargeFilesStayOutOfAHandoffCommit() {
        for name in [".env", "config/.env.production", "certs/server.pem", "id_ed25519", "secrets.json", "Signing.p12"] {
            #expect(HandoffGit.leaveOut(name, size: 10), "\(name)")
        }
        #expect(!HandoffGit.leaveOut("Sources/Environment.swift", size: 10))
        #expect(HandoffGit.leaveOut("build/app.zip", size: 6_000_000))
    }

    // MARK: Review

    @Test func aReviewWithImportantFindingsAddsAFixStepAfterTheTask() throws {
        let dir = try makeTempDir("review")
        defer { removeTemp(dir) }
        var plan = FeaturePlan(request: "Shop")
        plan.steps = [FeaturePlan.Step(id: "1", title: "Shop screen"), FeaturePlan.Step(id: "2", title: "Checkout")]
        let run = UUID()
        let file = """
        {"plan":"\(plan.id.uuidString)","task":"1","run":"\(run.uuidString)","verdict":"changes","findings":[
         {"severity":"important","file":"src/Shop.luau","summary":"Price is read from the client"},
         {"severity":"minor","file":"/etc/passwd","summary":"Naming"}]}
        """
        try write(file, to: dir.appending(path: TaskReview.path(plan, step: plan.steps[0])))
        guard case .review(let review) = TaskReview.read(plan, step: plan.steps[0], run: run, folder: dir.path, since: .distantPast) else {
            Issue.record("not read"); return
        }
        #expect(review.findings[1].file == nil, "a path outside the project is dropped")
        #expect(TaskReview.summary(review, reviewer: "codex") == "Reviewed by Codex: 1 important finding")
        let fix = try #require(TaskReview.fixStep(review, after: plan.steps[0], reviewer: "codex", in: plan))
        #expect(fix.id == "1r" && fix.reviewOf == "1" && fix.files == ["src/Shop.luau"] && fix.detail?.contains("Price is read from the client") == true)
        // Another run's review is not this one's.
        guard case .problem = TaskReview.read(plan, step: plan.steps[0], run: UUID(), folder: dir.path, since: .distantPast) else {
            Issue.record("another run"); return
        }
        #expect(TaskReview.prompt(plan, step: plan.steps[0], run: run, author: "codex", base: "abc123").contains("git diff abc123"))
    }

    // MARK: ForgeMaster

    @Test func anAnswerMustComeFromAGivenSource() {
        let sources = [ForgeMaster.Source(name: "decisions.md", text: "Use SaveService for all player data.")]
        let good = #"Sure. {"answer": "Merge PlayerData into SaveService.", "source": "decisions.md"}"#
        #expect(ForgeMaster.parseAnswer(good, sources: sources) == ForgeMaster.Answer(text: "Merge PlayerData into SaveService.", source: "decisions.md"))
        #expect(ForgeMaster.parseAnswer(#"{"answer": null, "source": ""}"#, sources: sources) == nil)
        #expect(ForgeMaster.parseAnswer(#"{"answer": "Yes", "source": "my intuition"}"#, sources: sources) == nil)
        #expect(ForgeMaster.parseAnswer("not json", sources: sources) == nil)
        let prompt = ForgeMaster.answerPrompt(question: "Merge?", task: "1 — Saves", sources: sources)
        #expect(prompt.contains("<source name=\"decisions.md\">") && prompt.contains("return null"))
    }

    @Test func forgeMasterRunsWithoutToolsInAnEmptyFolder() throws {
        let request = try #require(ForgeMaster.request(program: URL(fileURLWithPath: "/usr/local/bin/claude"), model: "haiku", prompt: "hi", base: ["CLAUDECODE": "1"]))
        #expect(request.arguments.contains("--print") && request.arguments.contains("--no-session-persistence"))
        let tools = try #require(request.arguments.firstIndex(of: "--tools"))
        #expect(request.arguments[tools + 1] == "" && request.arguments.suffix(2) == ["--model", "haiku"])
        #expect(request.stdin == Data("hi".utf8) && request.environment?["CLAUDECODE"] == nil)
        let codex = try #require(ForgeMaster.request(program: URL(fileURLWithPath: "/x/codex"), model: nil, prompt: "hi"))
        #expect(codex.arguments == ["exec", "--skip-git-repo-check", "--sandbox", "read-only", "--ephemeral", "-"])
        #expect(ForgeMaster.request(program: URL(fileURLWithPath: "/x/opencode"), model: nil, prompt: "hi") == nil)
    }

    @Test func groupProposalsAreChangesOnlyAndNeverDemo() {
        var a = Product(name: "Island Tycoon"); a.group = "Products"
        var b = Product(name: "Billing API"); b.group = "Client work"
        var demo = Product(name: "Demo Shop"); demo.isDemo = true
        let answer = #"{"groups": {"island-tycoon": "Games", "billing-api": "Client work", "demo-shop": "Games", "ghost": "X"}}"#
        let proposals = ForgeMaster.parseGroups(answer, products: [a, b, demo])
        #expect(proposals == [ForgeMaster.GroupProposal(productID: a.id, from: "Products", to: "Games")])
        var portfolio = Portfolio()
        portfolio.products = [a, b, demo]
        #expect(ForgeMaster.apply(proposals, to: &portfolio) == 1 && portfolio.products[0].group == "Games")
    }

    @Test func theDailyBudgetResetsEachDay() {
        let budget = ForgeMaster.WakeBudget(day: ForgeMaster.WakeBudget.dayKey(now), count: 2)
        #expect(!budget.allows(limit: 2, on: now) && budget.allows(limit: 3, on: now))
        #expect(budget.allows(limit: 2, on: now.addingTimeInterval(86_400 * 2)))
        #expect(budget.spending(on: now).count == 3)
    }

    // MARK: Requests and status

    @Test func requestsAreCheckedWrittenAndReadInOrder() throws {
        let dir = try makeTempDir("inbox")
        defer { removeTemp(dir) }
        let location = StoreLocation(directory: dir)
        #expect(throws: OverseerInbox.InboxError.self) { try OverseerInbox.add(.init(kind: .switchAgent, product: "shop", agent: "nobody"), location: location) }
        #expect(OverseerInbox.Request(kind: .answer, product: "shop", text: "ghp_0123456789abcdefghijklmnopqrstuvwxyzAB").problem != nil)
        try OverseerInbox.add(.init(kind: .switchAgent, product: "shop", agent: "agy", source: "remote"), location: location)
        try OverseerInbox.add(.init(kind: .groups, groups: ["shop": "Client work"]), location: location)
        try "{".write(to: OverseerInbox.directory(location).appending(path: "zz.json"), atomically: true, encoding: .utf8)
        let pending = OverseerInbox.pending(location)
        #expect(pending.items.map(\.request.kind) == [.switchAgent, .groups] && pending.unreadable.count == 1)
        #expect(pending.items[0].request.source == "remote")
    }

    @Test func theStatusFileReadsBackAsText() throws {
        let dir = try makeTempDir("status")
        defer { removeTemp(dir) }
        let location = StoreLocation(directory: dir)
        let status = OverseerStatus(written: now, rows: [.init(product: "Shop", slug: "shop", plan: "Checkout", task: "2 — Cart", agent: "codex",
                                                               state: "Out of usage", detail: "Stopped at its usage limit", since: now, agentLeft: 0)],
                                    usage: [.init(agent: "agy", left: 88, resets: nil)], queue: ["Shop › Checkout"], queueStarts: now.addingTimeInterval(3_600),
                                    queueActive: true, recent: ["Moved task 2 to agy"])
        try status.write(location)
        let text = try #require(OverseerStatus.read(location)).text(now: now)
        #expect(text.contains("Shop · Checkout › 2 — Cart") && text.contains("Codex · Out of usage") && text.contains("Antigravity (agy): 88%"))
        #expect(text.contains("Queue (starts in 1h)") && text.contains("Moved task 2 to agy"))
        #expect(OverseerStatus(written: now.addingTimeInterval(-900), rows: [], usage: [], queue: [], queueStarts: nil, queueActive: false, recent: [])
            .text(now: now).contains("may not be running"))
    }

    // MARK: Queue

    @Test func theQueueRunsInOrderOnePerProductUpToTheLimit() {
        var settings = OverseerSettings()
        let p1 = UUID(), p2 = UUID()
        let a = OverseerSettings.QueueItem(productID: p1, planID: UUID()), b = OverseerSettings.QueueItem(productID: p1, planID: UUID())
        let c = OverseerSettings.QueueItem(productID: p2, planID: UUID())
        settings.queue = [a, b, c]
        #expect(OverseerQueue.toStart(settings, running: [], finished: [], stuck: []) == [a])
        settings.queueParallel = 2
        #expect(OverseerQueue.toStart(settings, running: [], finished: [], stuck: []) == [a, c], "b waits: same product as a")
        #expect(OverseerQueue.toStart(settings, running: [a.planID], finished: [], stuck: []) == [c])
        #expect(OverseerQueue.toStart(settings, running: [], finished: [a.planID], stuck: [c.planID]) == [b])
        settings.queueActive = true
        settings.queueStartsAt = now.addingTimeInterval(60)
        #expect(!OverseerQueue.isDue(settings, now: now) && OverseerQueue.isDue(settings, now: now.addingTimeInterval(61)))
        let eleven = OverseerQueue.next(hour: 23, after: now)
        #expect(eleven > now && Calendar.current.component(.hour, from: eleven) == 23)
    }
}
