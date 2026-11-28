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
