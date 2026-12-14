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
