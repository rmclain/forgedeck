import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct WorkStatusTests {
    private func portfolio() -> (Portfolio, FeaturePlan, FeaturePlan) {
        var running = FeaturePlan(request: "Unify providers", createdAt: fixedNow)
        running.title = "Unify providers"
        running.phase = .executing
        running.autoContinue = true
        running.steps = (1...5).map { FeaturePlan.Step(id: "\($0)", title: "Step \($0)") }
        running.steps[0].doneAt = fixedNow
        running.steps[1].doneAt = fixedNow
        running.steps[3].skipped = true
        var idle = FeaturePlan(request: "Level editor", createdAt: fixedNow)
        idle.title = "Level editor"
        idle.phase = .executing
        idle.steps = [.init(id: "1", title: "Grid"), .init(id: "2", title: "Save files")]
        idle.steps[0].doneAt = fixedNow
        var finished = FeaturePlan(request: "Old", createdAt: fixedNow)
        finished.phase = .done
        var a = Product(name: "MediaForge")
        a.slug = "mediaforge"
        a.plans = [running, finished]
        var b = Product(name: "BlockBreak")
        b.slug = "blockbreak"
        b.plans = [idle]
        var portfolio = Portfolio()
        portfolio.products = [b, a]
        return (portfolio, running, idle)
    }

    @Test func eachPlanShowsItsTaskNumberAndTheAgentOnIt() {
        let (portfolio, running, idle) = portfolio()
        let now = Date.now
        let overseer = OverseerStatus(
            written: now.addingTimeInterval(-20),
            rows: [.init(product: "MediaForge", slug: "mediaforge", plan: running.name, task: "3 — Step 3", agent: "claude", state: "Working",
                         detail: "Working on the task", since: now.addingTimeInterval(-840), agentLeft: 60, planID: running.id, stepID: "3"),
                   .init(product: "Wild Islands", slug: "wild-islands", plan: "", task: "Claude Code", agent: "codex", state: "Your turn",
                         detail: "Finished its turn", since: now.addingTimeInterval(-300), agentLeft: nil, isSession: true)],
            usage: [.init(agent: "claude", left: 62, resets: nil)], queue: [], queueStarts: nil, queueActive: false, recent: [])
        let work = WorkStatus.make(portfolio: portfolio, overseer: overseer, now: now)
        #expect(work.live)
        #expect(work.plans.map(\.product) == ["MediaForge", "BlockBreak"], "agents at work first")
        let first = work.plans[0]
        // Step 4 is deferred, so the plan has 4 chosen tasks; 2 done, the current one is the 3rd.
        #expect(first.taskNumber == 3 && first.taskCount == 4 && first.done == 2 && first.agent == "claude")
        #expect(work.plans[1].agent == nil && work.plans[1].taskNumber == 2 && work.plans[1].taskCount == 2)
        #expect(work.sessions.count == 1)
        let text = work.text(now: now)
        #expect(text.contains("2 agents at work"))
        #expect(text.contains("Task 3/4 · Step 3"))
        #expect(text.contains("● Working · Claude Code · 14m") || text.contains("● Working · Claude · 14m"), "\(text)")
        #expect(text.contains("No agent running · start the next task"))
        #expect(text.contains("Usage left: "))
        #expect(!text.contains("Old"), "finished plans stay out")
        #expect(text.split(separator: "\n").allSatisfy { $0.count <= 72 }, "fits a phone")
    }

    @Test func rowsWithoutPlanIDsMatchByPlanName() {
        let (portfolio, running, _) = portfolio()
        let now = Date.now
        let old = OverseerStatus(written: now, rows: [.init(product: "MediaForge", slug: "mediaforge", plan: running.name, task: "3 — Step 3", agent: "claude",
                                                            state: "Working", detail: "", since: now, agentLeft: nil)],
                                 usage: [], queue: [], queueStarts: nil, queueActive: false, recent: [])
        let work = WorkStatus.make(portfolio: portfolio, overseer: old, now: now)
        #expect(work.plans.first { $0.planID == running.id }?.agent == "claude" && work.sessions.isEmpty)
    }

    @Test func withTheAppClosedThePlansShowWithoutLiveStates() {
        let (portfolio, _, _) = portfolio()
        let now = Date.now
        let stale = OverseerStatus(written: now.addingTimeInterval(-3_600), rows: [], usage: [], queue: [], queueStarts: nil, queueActive: false, recent: [])
        let work = WorkStatus.make(portfolio: portfolio, overseer: stale, now: now)
        #expect(!work.live && work.plans.count == 2 && work.plans.allSatisfy { $0.agent == nil })
        #expect(work.text(now: now).contains("is not running"))
        #expect(WorkStatus.make(portfolio: Portfolio(), overseer: nil, now: now).text(now: now).contains("Nothing in progress"))
    }
}
