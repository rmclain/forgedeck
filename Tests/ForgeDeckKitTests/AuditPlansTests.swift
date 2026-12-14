import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct AuditPlansTests {
    func running() -> FeaturePlan {
        var plan = FeaturePlan(request: "Dark mode")
        plan.phase = .executing
        plan.steps = [.init(id: "1", title: "CSS variables"), .init(id: "2", title: "Dark palette"),
                      .init(id: "3", title: "Theme attribute"), .init(id: "4", title: "Switcher")]
        plan.steps[0].doneAt = .now
        return plan
    }

    @Test func aRunningTaskAddsTasksAfterItselfOnce() {
        let run = UUID()
        let changes = PlanChanges(add: [.init(title: "Chart colors", detail: "Charts follow the theme"),
                                        .init(title: "Docs", after: "4"),
                                        .init(title: "Early", after: "1")])
        let outcome = PlanChanges.apply(changes, task: "2", run: run, to: running())
        let ids = outcome.plan.steps.map(\.id)
        #expect(outcome.added.count == 3)
        // Right after task 2; a task named before it falls back to after task 2 and its earlier additions.
        #expect(ids[0...3] == ["1", "2", outcome.added[0], outcome.added[2]])
        #expect(ids.last == outcome.added[1], "after task 4, as asked")
        #expect(outcome.plan.steps.filter { $0.addedByTask == "2" }.count == 3 && outcome.plan.steps.allSatisfy { $0.added != true })
        #expect(outcome.plan.phase == .executing)
        // Reading the same checkpoint again changes nothing.
        let again = PlanChanges.apply(changes, task: "2", run: run, to: outcome.plan)
        #expect(again.plan == outcome.plan && !again.changed)
    }

    @Test func aTaskChangesOnlyLaterTasksThePersonDidNotWrite() {
        var plan = running()
        plan.steps[3].editedByPerson = true
        let changes = PlanChanges(edit: [.init(task: "3", detail: "Also support auto"), .init(task: "1", title: "Redo"),
                                         .init(task: "4", title: "Override"), .init(task: "9", title: "Nope")])
        let outcome = PlanChanges.apply(changes, task: "2", run: UUID(), to: plan)
        #expect(outcome.edited == ["3"] && outcome.plan.steps[2].detail == "Also support auto" && outcome.plan.steps[2].editedByTask == "2")
        #expect(outcome.plan.steps[0].title == "CSS variables" && outcome.plan.steps[3].title == "Switcher")
        #expect(outcome.refused.count == 3)
        // Not while the plan is under review.
        var ready = running()
        ready.phase = .ready
        #expect(!PlanChanges.apply(changes, task: "2", run: UUID(), to: ready).changed)
    }

    @Test func aTaskAddsAtMostFive() {
        let adds = (1...8).map { PlanChanges.Add(title: "Extra \($0)") }
        let outcome = PlanChanges.apply(PlanChanges(add: adds), task: "2", run: UUID(), to: running())
        #expect(outcome.added.count == PlanChanges.maxAddsPerTask && outcome.refused.count == 3)
    }

    @Test func checkpointsCarryPlanChangesAndBadOnesDontCostTheReport() throws {
        let plan = UUID(), run = UUID()
        let good = #"{"plan":"\#(plan)","revision":"1","task":"2","run":"\#(run)","status":"completed","summary":"Done","planChanges":{"add":[{"title":"Chart colors"}],"edit":[{"task":"3","detail":"More"}]}}"#
        let checkpoint = try JSONDecoder().decode(PlanWorkspace.Checkpoint.self, from: Data(good.utf8))
        #expect(checkpoint.planChanges?.add?.first?.title == "Chart colors" && checkpoint.planChanges?.edit?.first?.task == "3")
        let bad = #"{"plan":"\#(plan)","revision":"1","task":"2","run":"\#(run)","status":"completed","summary":"Done","planChanges":"add a task"}"#
        let kept = try JSONDecoder().decode(PlanWorkspace.Checkpoint.self, from: Data(bad.utf8))
        #expect(kept.planChanges == nil && kept.summary == "Done")
        var running = FeaturePlan(request: "x")
        running.steps = [.init(id: "1", title: "One")]
        let prompt = PlanWorkspace.taskPrompt(running, step: running.steps[0], run: run)
        #expect(prompt.contains("\"planChanges\"") && prompt.contains("Only this task and later tasks"))
    }

    @Test func auditPlansFitTheProduct() {
        #expect(AuditPlans.focuses(for: .game) == [.experience, .gameplay, .security])
        #expect(AuditPlans.focuses(for: .saas) == [.experience, .security])
        var product = Product(name: "Lumen")
        product.slug = "lumen"
        let brief = AuditPlans.request(.security, kind: .saas, product: product, focus: "Payments")
        #expect(brief.contains("# Security audit of Lumen") && brief.contains("(SaaS)") && brief.contains("Payments"))
        #expect(brief.contains("repo map") && brief.contains("Change no code") && brief.contains("tenant isolation"))
        let ux = AuditPlans.request(.experience, kind: .webApp, product: product, focus: "")
        #expect(ux.contains("screenshots") && !ux.contains("The person asked to focus on"))
        let play = AuditPlans.request(.gameplay, kind: .game, product: product, focus: "")
        #expect(play.contains("play a short session"))
        #expect(AuditPlans.summary(.security, kind: .saas).contains("for a SaaS"))
        #expect(AuditPlans.summary(.security, kind: .api).contains("for an API or service"))
    }

    @Test func oldPlansLoadWithoutTheNewFields() throws {
        let plan = running()
        let decoded = try JSONDecoder().decode(FeaturePlan.self, from: JSONEncoder().encode(plan))
        #expect(decoded.audit == nil && decoded.appliedAgentChanges == nil && decoded.steps[1].addedByTask == nil)
    }
}
