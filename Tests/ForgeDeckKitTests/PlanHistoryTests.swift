import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct PlanHistoryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func plan(_ name: String, done: Date?, created: Date? = nil) -> FeaturePlan {
        var plan = FeaturePlan(request: name, createdAt: created ?? start)
        if let done { plan.phase = .done; plan.doneAt = done }
        return plan
    }

    @Test func finishedPlansStayNewestFirstWithNoLimit() {
        let plans = (0..<40).map { plan("p\($0)", done: start.addingTimeInterval(Double($0) * 60)) } + [plan("open", done: nil)]
        let history = PlanHistory.done(plans)
        #expect(history.count == 40)
        #expect(history.first?.request == "p39")
        #expect(!history.contains { $0.request == "open" })
    }

    @Test func aPlanMarkedDoneWithoutADateSortsByWhenItWasMade() {
        var old = plan("old", done: nil, created: start.addingTimeInterval(-3_600))
        old.phase = .done
        let history = PlanHistory.done([old, plan("new", done: start)])
        #expect(history.map(\.request) == ["new", "old"])
    }

    @Test func historyAcrossProductsLeavesDemosOut() {
        var real = Product(name: "Real")
        real.plans = [plan("a", done: start), plan("b", done: start.addingTimeInterval(60))]
        var demo = Product(name: "Demo")
        demo.isDemo = true
        demo.plans = [plan("demo", done: start.addingTimeInterval(120))]
        let entries = PlanHistory.entries([real, demo])
        #expect(entries.map(\.plan.request) == ["b", "a"])
        #expect(PlanHistory.entries([real, demo], includingDemo: true).first?.plan.request == "demo")
    }

    @Test func theAgentsThatRanItAreNamedOnce() {
        var p = plan("x", done: start)
        p.steps = [FeaturePlan.Step(id: "1", title: "one"), FeaturePlan.Step(id: "2", title: "two"), FeaturePlan.Step(id: "3", title: "three")]
        for i in p.steps.indices { p.steps[i].doneAt = start }
        p.steps[1].agent = "codex"
        #expect(PlanHistory.agents(p, default: "claude") == ["Claude Code", "Codex"])
    }
}

@Suite struct PlanNumberingTests {
    func plan(_ ids: [String]) -> FeaturePlan {
        var plan = FeaturePlan(id: UUID(), request: "r", createdAt: .now)
        plan.phase = .executing
        plan.steps = ids.map { FeaturePlan.Step(id: $0, title: "Task " + $0) }
        return plan
    }

    @Test func titlesDontRepeatTheirID() {
        #expect(StepTitles.withoutID("S01 · Freeze the contract", id: "S01") == "Freeze the contract")
        #expect(StepTitles.withoutID("S08b: Act palettes", id: "S08b") == "Act palettes")
        #expect(StepTitles.withoutID("S08b · Act palettes", id: "1") == "S08b · Act palettes", "another id stays")
        #expect(StepTitles.withoutID("S01x builds", id: "S01") == "S01x builds", "a longer word isn't the id")
        #expect(StepTitles.withoutID("S01", id: "S01") == "S01")
    }

    @Test func stepsAreNumberedByPlace() {
        let p = plan(["S01", "2", "S02"])
        #expect(p.steps.map { p.number(of: $0) } == [1, 2, 3])
    }

    @Test func agentTasksAreNamedAfterTheTaskThatAskedAndAddedOnceAcrossSessions() {
        var p = plan(["S06", "S07", "S08"])
        let changes = PlanChanges(add: [.init(title: "Open and save projects", after: "S07")])
        let first = PlanChanges.apply(changes, task: "S07", run: UUID(), to: p)
        #expect(first.added == ["S07a"])
        p = first.plan
        // The task paused and resumed in a fresh session, which kept the planChanges in its new checkpoint.
        let resumed = PlanChanges.apply(changes, task: "S07", run: UUID(), to: p)
        #expect(resumed.added.isEmpty)
        #expect(resumed.plan.steps.map(\.id) == ["S06", "S07", "S07a", "S08"])
        // The same work in other spacing or a final period is the same task.
        let again = PlanChanges.apply(PlanChanges(add: [.init(title: "open and save  projects.")]), task: "S07", run: UUID(), to: p)
        #expect(again.added.isEmpty)
        let second = PlanChanges.apply(PlanChanges(add: [.init(title: "Another")]), task: "S07", run: UUID(), to: p)
        #expect(second.added == ["S07b"])
    }

    @Test func anAgentCanEditItsOwnTaskButNotEarlierOrPersonWrittenOnes() {
        var p = plan(["S01", "S02", "S03"])
        p.steps[2].editedByPerson = true
        let own = PlanChanges.apply(PlanChanges(edit: [.init(task: "S02", detail: "Narrower scope")]), task: "S02", run: UUID(), to: p)
        #expect(own.edited == ["S02"] && own.plan.steps[1].detail == "Narrower scope")
        let earlier = PlanChanges.apply(PlanChanges(edit: [.init(task: "S01", title: "x")]), task: "S02", run: UUID(), to: p)
        #expect(earlier.edited.isEmpty && earlier.refused.count == 1)
        let person = PlanChanges.apply(PlanChanges(edit: [.init(task: "S03", title: "x")]), task: "S02", run: UUID(), to: p)
        #expect(person.edited.isEmpty && person.refused.count == 1)
    }
}
