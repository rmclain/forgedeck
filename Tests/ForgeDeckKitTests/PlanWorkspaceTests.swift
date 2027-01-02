import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct PlanWorkspaceTests {
    @Test func fullBriefAndTasksSurviveRestartAndWatchReports() throws {
        let folder = try makeTempDir()
        defer { removeTemp(folder) }
        var plan = FeaturePlan(request: String(repeating: "long brief ", count: 2_000), createdAt: fixedNow)
        plan.steps = [.init(id: "1", title: "First", detail: "Acceptance: tests pass"), .init(id: "2", title: "Second")]
        plan.phase = .executing
        plan.executedAt = fixedNow
        var product = Product(name: "Test")
        var checkout = LocalCheckout()
        checkout.name = "Local"
        checkout.path = folder.path
        product.checkouts = [checkout]
        product.plans = [plan]
        try PlanWorkspace.save(plan, folder: folder.path)
        let base = folder.appending(path: PlanWorkspace.path(plan))
        #expect(try String(contentsOf: base.appending(path: "brief.md"), encoding: .utf8) == plan.request)
        #expect(FileManager.default.fileExists(atPath: base.appending(path: "tasks/task-1.md").path))
        let saved = try JSONDecoder().decode(FeaturePlan.self, from: Data(contentsOf: base.appending(path: "plan.json")))
        #expect(saved == plan)
        let run = try PlanWorkspace.prepareTask(plan, step: plan.steps[0], folder: folder.path)
        let before = AgentFiles.stamps(product)
        var checkpoint = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: run, status: .blocked,
                                                  summary: "Need a decision", changedFiles: ["src/a.swift"], checks: [], unverified: ["Tests"],
                                                  blockers: ["Missing API"], nextAction: "Choose API")
        let url = base.appending(path: "checkpoints/task-1.json")
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(AgentFiles.changed(from: before, to: AgentFiles.stamps(product)).contains(PlanWorkspace.root))
        let blocked = PlanWorkspace.read(product)
        #expect(blocked.count == 1 && PlanWorkspace.completionReports(blocked).isEmpty)
        try PlanWorkspace.archive(blocked, product: product)
        try PlanWorkspace.archive(blocked, product: product)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.appending(path: "history").path).count == 1)
        checkpoint.status = .completed
        checkpoint.checks = ["swift test: passed"]
        checkpoint.unverified = []
        checkpoint.blockers = []
        try JSONEncoder().encode(checkpoint).write(to: url)
        let completion = PlanWorkspace.completionReports(PlanWorkspace.read(product))
        let result = FeaturePlans.applyProgress(completion, to: [plan])
        #expect(result.stepsDone == 1 && result.plans[0].steps[0].isDone)
        #expect(!result.plans[0].steps[1].isDone)
        checkpoint.run = UUID()
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(PlanWorkspace.read(product).isEmpty)
        checkpoint.run = run
        checkpoint.changedFiles = ["../../outside"]
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(PlanWorkspace.read(product).isEmpty)
        checkpoint.changedFiles = []
        checkpoint.revision = "old"
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(PlanWorkspace.read(product).isEmpty)
    }

    private func dispatched() throws -> (URL, Product, FeaturePlan, UUID, URL) {
        let folder = try makeTempDir()
        var plan = FeaturePlan(request: "brief", createdAt: fixedNow)
        plan.steps = [.init(id: "1", title: "Audit"), .init(id: "2", title: "Art pass")]
        plan.phase = .executing
        var product = Product(name: "Test")
        var checkout = LocalCheckout()
        checkout.path = folder.path
        product.checkouts = [checkout]
        product.plans = [plan]
        try PlanWorkspace.save(plan, folder: folder.path)
        let run = try PlanWorkspace.prepareTask(plan, step: plan.steps[0], folder: folder.path)
        return (folder, product, plan, run, folder.appending(path: PlanWorkspace.path(plan) + "/checkpoints/task-1.json"))
    }

    @Test func checksWrittenAsObjectsStillFinishTheTask() throws {
        let (folder, product, plan, run, url) = try dispatched()
        defer { removeTemp(folder) }
        let json = """
        {"plan":"\(plan.id.uuidString)","revision":"\(PlanWorkspace.revision(plan))","task":"1","run":"\(run.uuidString)","status":"completed",
         "summary":"Audited the repo","changedFiles":["docs/PROJECT_AUDIT.md","Assets/TutorialInfo (deleted)"],
         "checks":[{"command":"unity test . --mode EditMode","result":"passed: 6/6, exit 0"},{"command":"orphan .meta scan","result":"none"}],
         "unverified":[],"blockers":[],"nextAction":"Task complete."}
        """
        try Data(json.utf8).write(to: url)
        let (reports, problems) = PlanWorkspace.inspect(product)
        #expect(problems.isEmpty)
        #expect(reports.first?.checkpoint.checks == ["unity test . --mode EditMode: passed: 6/6, exit 0", "orphan .meta scan: none"])
        let result = FeaturePlans.applyProgress(PlanWorkspace.completionReports(reports), to: [plan])
        #expect(result.stepsDone == 1 && result.plans[0].steps[0].isDone)
    }

    /// A task about secret handling describes token patterns in its summary. That once dropped the whole report,
    /// so a finished task stayed pending; now the text is masked and the task counts.
    @Test func aSummaryThatMentionsTokenPatternsStillFinishesTheTaskMasked() throws {
        let (folder, product, plan, run, url) = try dispatched()
        defer { removeTemp(folder) }
        let checkpoint = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: run, status: .completed,
                                                  summary: "Secret scan refuses *PASSWORD=/TOKEN= assignments and keys like AKIA0123456789ABCDEF.",
                                                  checks: ["token: SELFTEST-value passed"])
        try JSONEncoder().encode(checkpoint).write(to: url)
        let (reports, problems) = PlanWorkspace.inspect(product)
        #expect(problems.isEmpty)
        let summary = try #require(reports.first?.checkpoint.summary)
        #expect(!summary.contains("AKIA0123456789ABCDEF") && summary.contains(Redactor.mask))
        #expect(reports.first?.checkpoint.checks.first?.contains("SELFTEST") == false)
        let result = FeaturePlans.applyProgress(PlanWorkspace.completionReports(reports), to: [plan])
        #expect(result.stepsDone == 1 && result.plans[0].steps[0].isDone)
        #expect(result.plans[0].steps[0].summary?.contains("AKIA0123456789ABCDEF") == false)
    }

    /// A locked screen once held a plan for three hours: every line of code was done, and the agent could only say blocked.
    @Test func aTaskThatOnlyNeedsThePersonsCheckLetsThePlanGoOn() throws {
        let (folder, product, dispatched, run, url) = try dispatched()
        defer { removeTemp(folder) }
        var plan = dispatched
        plan.autoContinue = true
        let json = """
        {"plan":"\(plan.id.uuidString)","revision":"\(PlanWorkspace.revision(plan))","task":"1","run":"\(run.uuidString)","status":"needs_check",
         "summary":"Built","checks":["swift test: 191 passed"],"unverified":["13 window checks"],"blockers":[],
         "nextAction":"Unlock the Mac and run tools/selftest.sh","checkCommand":"tools/selftest.sh"}
        """
        try Data(json.utf8).write(to: url)
        let reports = PlanWorkspace.completionReports(PlanWorkspace.read(product))
        let first = FeaturePlans.applyProgress(reports, to: [plan])
        #expect(first.stepsDone == 1 && first.finished.isEmpty)
        #expect(first.plans[0].steps[0].needsCheck && first.plans[0].taskToContinue?.id == "2")
        #expect(FeaturePlans.applyProgress(reports, to: first.plans).stepsDone == 0, "reading the same report again changes nothing")

        // The second task waits on the same command, spaced differently: the plan is built, one check is left.
        let second = IssueReports.Report(entries: [], steps: [.init(plan: plan.id.uuidString, step: "2", check: .init(action: "Run it", command: " tools/selftest.sh "))], written: .now)
        let built = FeaturePlans.applyProgress([second], to: first.plans)
        #expect(built.finished.isEmpty && built.plans[0].isBuilt && !built.plans[0].isComplete && built.plans[0].phase == .executing)
        #expect(built.plans[0].checkGroups.count == 1 && built.plans[0].checkGroups[0].steps.map(\.id) == ["1", "2"])
        // The agent's done file can't settle a check; the person can, for both tasks at once.
        let file = try #require(IssueReports.parseReport(Data(#"{"steps":[{"plan":"\#(plan.id.uuidString)","step":"2","settlesCheck":true}]}"#.utf8)))
        #expect(FeaturePlans.applyProgress([.init(entries: [], steps: file.steps, written: .now)], to: built.plans).stepsDone == 0)
        let passed = IssueReports.Report(entries: [], steps: [.init(plan: plan.id.uuidString, step: "2", settlesCheck: true)], written: .now)
        let done = FeaturePlans.applyProgress([passed], to: built.plans)
        #expect(done.finished.count == 1 && done.plans[0].phase == .done && done.plans[0].checkGroups.isEmpty)
        let saved = try JSONDecoder().decode(FeaturePlan.self, from: JSONEncoder().encode(built.plans[0]))
        #expect(saved.checkGroups.count == 1)
    }

    @Test func aFailedCheckAddsAFixBeforeTheLaterTasks() throws {
        var plan = FeaturePlan(request: "brief", createdAt: fixedNow)
        plan.steps = [.init(id: "1", title: "Audit"), .init(id: "2", title: "Art pass")]
        plan.phase = .executing
        plan.autoContinue = true
        #expect(FeaturePlans.failCheck("1", note: "x", in: plan) == nil, "nothing waits on task 1")
        plan.steps[0].doneAt = .now
        plan.steps[0].personCheck = .init(action: "Play level 1")
        let result = try #require(FeaturePlans.failCheck("1", note: "The jump is too short", in: plan))
        #expect(result.plan.steps.map(\.id) == ["1", "1f", "2"] && result.plan.taskToContinue?.id == "1f")
        #expect(result.fix.detail?.contains("The jump is too short") == true && result.fix.detail?.contains("Play level 1") == true)
        #expect(result.plan.checkGroups.isEmpty)
    }

    @Test func aCheckForThePersonMustSayWhatToDoAndListNoBlockers() {
        var c = PlanWorkspace.Checkpoint(plan: UUID(), revision: "1", task: "1", run: UUID(), status: .needsCheck, summary: "Built", checks: ["ok"],
                                         unverified: ["window checks"])
        #expect(PlanWorkspace.notCounted(c) == "it doesn't say what you should check")
        c.nextAction = "Play it"
        #expect(PlanWorkspace.notCounted(c) == nil)
        c.blockers = ["the build fails"]
        #expect(PlanWorkspace.notCounted(c) == "it lists 1 blocker")
        c.blockers = []
        c.checks = []
        #expect(PlanWorkspace.notCounted(c) == "it lists no checks")
        #expect(AutoHelper.requiresHuman("Unlock the Mac, keep the display awake, and run tools/selftest.sh") != nil)
    }

    @Test func anUnusableCheckpointSaysWhy() throws {
        let (folder, product, plan, run, url) = try dispatched()
        defer { removeTemp(folder) }
        try Data(#"{"plan":"\#(plan.id.uuidString)","task":"1","status":"completed"}"#.utf8).write(to: url)
        let missing = PlanWorkspace.inspect(product)
        #expect(missing.reports.isEmpty)
        #expect(missing.problems.first?.problem.contains("\"revision\" is missing") == true, "\(missing.problems)")
        let checkpoint = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: UUID(), status: .completed,
                                                  summary: "Done", checks: ["ok"])
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(PlanWorkspace.inspect(product).problems.first?.problem.contains("run ID from another session") == true)
        let message = PlanWorkspace.fixMessage(plan, problem: PlanWorkspace.inspect(product).problems[0])
        #expect(!message.contains("\n") && message.contains("task-1.json") && message.contains("Change no code"))
        // A checkpoint for a task that was never dispatched is not the agent's report, and not a problem either.
        let other = url.deletingLastPathComponent().appending(path: "task-2.json")
        try Data("nope".utf8).write(to: other)
        #expect(PlanWorkspace.inspect(product).problems.allSatisfy { $0.task == "1" })
        _ = run
    }

    @Test func aDispatchWritesThePromptSoAnOpenAgentCanTakeItInOneLine() throws {
        let (folder, _, plan, run, _) = try dispatched()
        defer { removeTemp(folder) }
        let file = folder.appending(path: PlanWorkspace.promptPath(plan, step: plan.steps[0]))
        let prompt = try String(contentsOf: file, encoding: .utf8)
        #expect(prompt.contains(run.uuidString) && prompt.contains("checkpoints/task-1.json"))
        let line = PlanWorkspace.taskLine(plan, step: plan.steps[0])
        #expect(!line.contains("\n") && line.contains(PlanWorkspace.promptPath(plan, step: plan.steps[0])) && line.contains("task 1"))
    }

    @Test func aTaskPausedWithItsContextFullIsPickedUpAgainOnlyWhenContinuingAndUnderTheLimit() throws {
        let (folder, product, plan, run, url) = try dispatched()
        defer { removeTemp(folder) }
        var checkpoint = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: run, status: .paused,
                                                  summary: "Half the audit", nextAction: "Audit Assets/Art")
        try JSONEncoder().encode(checkpoint).write(to: url)
        let reports = PlanWorkspace.read(product)
        #expect(PlanWorkspace.taskToResume(plan, reports: reports) == nil, "Continue automatically is off")
        var on = plan
        on.autoContinue = true
        #expect(PlanWorkspace.taskToResume(on, reports: reports)?.id == "1")
        on.steps[0].resumes = PlanWorkspace.maxResumes
        #expect(PlanWorkspace.taskToResume(on, reports: reports) == nil, "paused too often: left to the person")
        on.steps[0].resumes = 1
        checkpoint.status = .blocked
        try JSONEncoder().encode(checkpoint).write(to: url)
        #expect(PlanWorkspace.taskToResume(on, reports: PlanWorkspace.read(product)) == nil, "blocked waits for the person")
        // Picking it up again is a new dispatch, so the old pause no longer counts and can't start it twice.
        checkpoint.status = .paused
        try JSONEncoder().encode(checkpoint).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-5)], ofItemAtPath: url.path)
        _ = try PlanWorkspace.prepareTask(on, step: on.steps[0], folder: folder.path)
        #expect(PlanWorkspace.taskToResume(on, reports: PlanWorkspace.read(product)) == nil)
        let prompt = PlanWorkspace.taskPrompt(on, step: on.steps[0], run: run)
        #expect(prompt.contains("status paused") && prompt.contains("log file") && prompt.contains("search it"))
    }

    @Test func handoffsStayShortAndPointAtTheFullReport() {
        let plan = FeaturePlan(request: "brief")
        let long = PlanWorkspace.Checkpoint(plan: plan.id, revision: "1", task: "8", run: UUID(), status: .blocked,
                                            summary: String(repeating: "Input actions rebuilt.\n", count: 200), nextAction: "Play it")
        let short = PlanWorkspace.Checkpoint(plan: plan.id, revision: "1", task: "7", run: UUID(), status: .completed, summary: "Arena built.")
        let text = PlanWorkspace.handoffs([short, long], plan: plan)
        #expect(text.contains("## Task 7 · completed\n\nArena built.") && text.contains("Next: Play it"))
        #expect(text.contains("(full: checkpoints/task-8.json)") && text.count < 2 * PlanWorkspace.handoffLimit)
    }

    @Test func aCompletedCheckpointSaysWhyItIsNotCounted() {
        var c = PlanWorkspace.Checkpoint(plan: UUID(), revision: "1", task: "1", run: UUID(), status: .completed, summary: "Done", checks: ["ok"])
        #expect(PlanWorkspace.notCounted(c) == nil)
        c.unverified = ["perf"]
        #expect(PlanWorkspace.notCounted(c) == "1 criterion is unverified")
        c.unverified = []
        c.checks = []
        #expect(PlanWorkspace.notCounted(c) == "it lists no checks")
        c.status = .working
        #expect(PlanWorkspace.notCounted(c) == nil)
    }

    @Test func promptIsFocusedAndAppOwnedFilesCannotEscapeThroughSymlinks() throws {
        let folder = try makeTempDir()
        let outside = try makeTempDir()
        defer { removeTemp(folder); removeTemp(outside) }
        var plan = FeaturePlan(request: "Entire original brief must not be injected")
        plan.steps = [.init(id: "1", title: "One"), .init(id: "2", title: "Unrelated future scope")]
        let prompt = PlanWorkspace.taskPrompt(plan, step: plan.steps[0], run: UUID())
        #expect(!prompt.contains(plan.request) && !prompt.contains("Unrelated future scope"))
        #expect(prompt.contains("before stopping") && prompt.contains("Stop after this task"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: ".forgedeck"), withDestinationURL: outside)
        #expect(throws: (any Error).self) { try PlanWorkspace.save(plan, folder: folder.path) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }
}
