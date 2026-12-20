import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct FeaturePlansTests {
    private let asked = Date(timeIntervalSince1970: 1_000)

    private func plan() -> FeaturePlan { FeaturePlan(request: "dark mode for the widget", createdAt: asked) }

    private func file(_ plan: FeaturePlan, steps: String? = nil, extra: String = "") -> Data {
        let steps = steps ?? """
        [{"id": "1", "title": "CSS variables", "detail": "Move colors", "files": ["src/widget.css"]},
         {"id": "2", "title": "Dark palette"}, {"id": "3", "title": "Switcher", "optional": true}]
        """
        return Data("""
        {"plan": "\(plan.id.uuidString)", "title": "Dark mode", "summary": "Use variables.", "steps": \(steps),
         "questions": ["Follow the host page?"], "risks": []\(extra)}
        """.utf8)
    }

    @Test func aGoodPlanFileBecomesTheChecklist() throws {
        let plan = plan()
        let parsed = FeaturePlans.parse(file(plan), written: asked.addingTimeInterval(30))
        #expect(parsed.isUsable && parsed.steps.map(\.id) == ["1", "2", "3"] && parsed.steps[2].optional == true)
        #expect(parsed.steps[0].files == ["src/widget.css"] && parsed.questions == ["Follow the host page?"] && parsed.risks.isEmpty)
        let result = FeaturePlans.applyFiles([parsed], to: [plan])
        #expect(result.ready.count == 1)
        let ready = try #require(result.plans.first)
        #expect(ready.phase == .ready && ready.name == "Dark mode" && ready.summary == "Use variables." && ready.steps.count == 3)
    }

    @Test func aFileIsCheckedAsUntrustedInput() {
        let plan = plan()
        let bad = FeaturePlans.parse(file(plan, steps: """
        [{"id": "1", "title": "a", "files": ["../../etc/passwd"]}, {"id": "1", "title": ""},
         {"id": "has space", "title": "x", "detail": "key sk_live_\("51Habcdefghijklmnopqrstuvwx")"}]
        """), written: asked)
        #expect(!bad.isUsable)
        #expect(bad.problems.contains { $0.contains("outside the project folder") })
        #expect(bad.problems.contains { $0.contains("repeats the id") } && bad.problems.contains { $0.contains("has no title") })
        #expect(bad.problems.contains { $0.contains("short id") } && bad.problems.contains { $0.contains("looks like a secret") })
        #expect(!FeaturePlans.parse(Data("nope".utf8), written: asked).isUsable)
        #expect(FeaturePlans.parse(Data("{\"steps\": [{\"id\": \"1\", \"title\": \"a\"}]}".utf8), written: asked).problems.contains { $0.contains("plan ID") })
        let many = "[" + (1...31).map { "{\"id\": \"\($0)\", \"title\": \"s\"}" }.joined(separator: ",") + "]"
        #expect(FeaturePlans.parse(file(plan, steps: many), written: asked).problems.contains { $0.contains("the most is 30") })
        #expect(FeaturePlans.isRelativePath("src/a.ts") && !FeaturePlans.isRelativePath("/etc/hosts") && !FeaturePlans.isRelativePath("~/x"))
    }

    @Test func aLongStepOrSummaryStillShowsThePlanInFull() throws {
        let plan = plan()
        let detail = String(repeating: "Hi3D costs up to 65 credits per image. ", count: 60)   // about 2,400 characters
        let title = String(repeating: "t", count: 260)
        let steps = "[{\"id\": \"1\", \"title\": \"\(title)\", \"detail\": \"\(detail)\"}, {\"id\": \"2\", \"title\": \"Golem\"}]"
        let summary = String(repeating: "Keep Unity 6000.6.8f1. ", count: 120)                 // about 2,800 characters
        var data = file(plan, steps: steps)
        data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Use variables.", with: summary).utf8)
        let parsed = FeaturePlans.parse(data, written: asked.addingTimeInterval(5))
        #expect(parsed.isUsable, "\(parsed.problems)")
        #expect(parsed.steps[0].detail == detail.trimmingCharacters(in: .whitespaces))
        #expect(parsed.steps[0].title.count == 200)
        #expect(parsed.summary == summary.trimmingCharacters(in: .whitespaces))
        #expect(FeaturePlans.applyFiles([parsed], to: [plan]).ready.count == 1)
    }

    @Test func aProblemGoesBackToTheAgentOnOneLine() {
        let plan = plan()
        let line = FeaturePlans.fixMessage(plan, problems: ["It has no steps.", "Step 2 repeats the id 1.\nAgain."])
        #expect(!line.contains("\n"))
        #expect(line.contains(plan.id.uuidString) && line.contains("It has no steps.") && line.contains("Step 2 repeats the id 1."))
        #expect(line.contains(PlanWorkspace.path(plan) + "/proposal.json") && line.contains("Change no code"))
    }

    @Test func onlyTheWaitingPlanWithTheSameIDTakesANewFile() {
        let plan = plan()
        let other = FeaturePlan(request: "other", createdAt: asked)
        // Written before the request: a leftover.
        #expect(FeaturePlans.applyFiles([FeaturePlans.parse(file(plan), written: asked.addingTimeInterval(-1))], to: [plan]).ready.isEmpty)
        // Another plan's file.
        #expect(FeaturePlans.applyFiles([FeaturePlans.parse(file(other), written: asked.addingTimeInterval(5))], to: [plan]).ready.isEmpty)
        // A plan already reviewed doesn't change under the person.
        var ready = plan
        ready.phase = .ready
        #expect(FeaturePlans.applyFiles([FeaturePlans.parse(file(plan), written: asked.addingTimeInterval(5))], to: [ready]).ready.isEmpty)
        // A broken file for the waiting plan explains itself.
        let broken = FeaturePlans.parse(file(plan, steps: "[]"), written: asked.addingTimeInterval(5))
        #expect(FeaturePlans.problems([broken], for: plan) == ["It has no steps."])
    }

    private func executing() -> FeaturePlan {
        let waiting = plan()
        var plan = FeaturePlans.applyFiles([FeaturePlans.parse(file(waiting), written: asked.addingTimeInterval(5))], to: [waiting]).plans[0]
        plan.steps[2].skipped = true
        plan.steps[0].note = "keep the old names\nas aliases"
        plan.phase = .executing
        plan.executedAt = asked.addingTimeInterval(60)
        return plan
    }

    @Test func reportedStepsTickOffAndTheLastOneFinishesThePlan() throws {
        let plan = executing()
        let id = plan.id.uuidString
        let early = IssueReports.Report(entries: [], steps: [.init(plan: id, step: "1")], written: asked.addingTimeInterval(30))
        #expect(FeaturePlans.applyProgress([early], to: [plan]).stepsDone == 0)
        let first = IssueReports.Report(entries: [], steps: [.init(plan: id, step: "1", summary: "Variables in place."), .init(plan: id, step: "3")],
                                        written: asked.addingTimeInterval(120))
        let partway = FeaturePlans.applyProgress([first], to: [plan])
        #expect(partway.stepsDone == 1 && partway.finished.isEmpty && partway.plans[0].progress == (1, 2))
        #expect(partway.plans[0].steps[0].summary == "Variables in place." && !partway.plans[0].steps[2].isDone)
        let both = IssueReports.Report(entries: [], steps: [.init(plan: id, step: "1"), .init(plan: id, step: "2")], written: asked.addingTimeInterval(200))
        let finished = FeaturePlans.applyProgress([both], to: partway.plans)
        #expect(finished.stepsDone == 1 && finished.finished.count == 1 && finished.plans[0].phase == .done)
    }

    @Test func theDoneReportCarriesStepsAlongsideIssues() throws {
        let parsed = try #require(IssueReports.parseReport(Data("{\"steps\": [{\"plan\": \"p\", \"step\": \"1\"}]}".utf8)))
        #expect(parsed.entries.isEmpty && parsed.steps == [.init(plan: "p", step: "1")])
        #expect(IssueReports.parseReport(Data("{}".utf8)) == nil)
    }

    @Test func continuingAutomaticallyPicksTheNextChosenTaskOnlyWhenOn() {
        var plan = executing()
        #expect(plan.taskToContinue == nil)
        plan.autoContinue = true
        #expect(plan.taskToContinue?.id == "1")
        plan.steps[0].doneAt = .now
        #expect(plan.taskToContinue?.id == "2")
        plan.steps[1].doneAt = .now
        #expect(plan.taskToContinue == nil, "step 3 is left out, so nothing is left")
        plan.phase = .done
        #expect(plan.taskToContinue == nil)
        let old = Data(#"{"request":"x","phase":"executing","createdAt":0,"requestedAt":0,"steps":[],"id":"\#(UUID().uuidString)"}"#.utf8)
        let decoder = JSONDecoder()
        #expect((try? decoder.decode(FeaturePlan.self, from: old))?.autoContinue == nil)
    }

    @Test func aNewProjectsSkillsComeFromItsKickoffPrompt() {
        var product = Product(name: "BlockMaker")
        product.slug = "blockmaker"
        var checkout = LocalCheckout()
        checkout.path = "/tmp/blockmaker-skills-test"
        let brief = "# BlockMaker\nA Unity 6 voxel editor.\n" + String(repeating: "x", count: 30_000)
        let prompt = SkillSuggestions.prompt(for: product, checkout: checkout, cli: "forgedeck", installedSkills: [], installedPlugins: [], brief: brief)
        #expect(prompt.contains("> A Unity 6 voxel editor.") && prompt.contains("folder is still empty") && prompt.contains("Do not plan or write code"))
        #expect(prompt.contains("(cut here") && !prompt.contains("git log --oneline"))
        let existing = SkillSuggestions.prompt(for: product, checkout: checkout, cli: "forgedeck", installedSkills: [], installedPlugins: [])
        #expect(existing.contains("git log --oneline") && !existing.contains("kickoff prompt"))
        var plan = FeaturePlan(request: brief)
        plan.waitingForSkills = true
        let decoded = try? JSONDecoder().decode(FeaturePlan.self, from: JSONEncoder().encode(plan))
        #expect(decoded?.waitingForSkills == true && decoded?.phase == .planning)
        #expect(FeaturePlan(request: "\n# BlockMaker kickoff\nmore").name == "BlockMaker kickoff")
    }

    @Test func thePersonCanAddRemoveAndMoveStepsWhileReviewingOrRunning() throws {
        let waiting = plan()
        let ready = FeaturePlans.applyFiles([FeaturePlans.parse(file(waiting), written: asked.addingTimeInterval(5))], to: [waiting]).plans[0]
        var edited = try FeaturePlans.addStep(to: ready, title: "  Docs page\nfor themes ", detail: "Acceptance: page builds").get()
        #expect(edited.steps.map(\.id) == ["1", "2", "3", "4"] && edited.steps[3].title == "Docs page for themes" && edited.steps[3].added == true)
        #expect(FeaturePlans.addStep(to: ready, title: "  ") == .failure(.noTitle))
        #expect(FeaturePlans.addStep(to: ready, title: "Use key sk_live_\("51Habcdefghijklmnopqrstuvwx")") == .failure(.secret))
        edited = try #require(FeaturePlans.moveStep("4", by: -1, in: edited))
        #expect(edited.steps.map(\.id) == ["1", "2", "4", "3"])
        #expect(FeaturePlans.moveStep("1", by: -1, in: edited) == nil)
        edited = try FeaturePlans.removeStep("3", from: edited).get()
        #expect(edited.steps.map(\.id) == ["1", "2", "4"])
        let line = FeaturePlans.reviseMessage(edited, note: "")
        #expect(line.contains("I added step 4 (Docs page for themes); keep it") && !line.contains("\n"))
        // Running: a finished step stays; removing the last open step finishes the plan.
        var running = edited
        running.phase = .executing
        running.steps[0].doneAt = asked
        running.steps[1].doneAt = asked
        #expect(FeaturePlans.removeStep("1", from: running) == .failure(.done))
        let finished = try FeaturePlans.removeStep("4", from: running, now: asked).get()
        #expect(finished.phase == .done && finished.doneAt == asked)
        var done = finished
        done.steps = [done.steps[0]]
        let reopened = try FeaturePlans.addStep(to: done, title: "More").get()
        #expect(reopened.phase == .executing && reopened.doneAt == nil, "a step added to a finished plan opens it again")
        #expect(FeaturePlans.addStep(to: plan(), title: "More") == .failure(.notEditable), "not while the plan is being written")
        let added = try FeaturePlans.addStep(to: running, title: "Polish", after: "1").get()
        #expect(added.steps.map(\.id) == ["1", "5", "2", "4"], "ids never repeat and it goes where asked")
    }

    @Test func leftOutStepsBecomeIssues() {
        let issues = FeaturePlans.issuesForSkippedSteps(executing())
        #expect(issues.map(\.title) == ["Switcher"] && issues[0].notes.contains("Left out of the plan"))
    }

    @Test func theMessagesSayWhatToDoAndStayOnOneLineWhenTyped() {
        var product = Product(name: "Acme")
        product.slug = "acme"
        let waiting = plan()
        let prompt = FeaturePlans.planPrompt(waiting, issue: nil, product: product)
        #expect(prompt.contains("Plan ID: \(waiting.id.uuidString)") && prompt.contains(PlanWorkspace.path(waiting) + "/proposal.json"))
        #expect(prompt.contains("change no code") && prompt.contains("Do not push, deploy"))
        let plan = executing()
        let line = FeaturePlans.executeMessage(plan, note: "small commits\nplease")
        #expect(!line.contains("\n") && !line.contains("\r"))
        #expect(line.contains("1 (CSS variables), 2 (Dark palette)") && line.contains("Skip step 3"))
        #expect(line.contains("step 1: keep the old names as aliases") && line.contains("Overall: small commits please."))
        #expect(line.contains(IssueReports.relativePath) && line.contains("\"plan\": \"\(plan.id.uuidString)\""))
        let full = FeaturePlans.executePrompt(plan, note: nil, product: product)
        #expect(full.contains("1. CSS variables — Move colors") && full.contains("Left out, don't do: 3. Switcher"))
        let revise = FeaturePlans.reviseMessage(plan, note: "fewer steps")
        #expect(!revise.contains("\n") && revise.contains("fewer steps.") && revise.contains("same plan ID"))
    }

    // MARK: Predictions

    private func questionFile(_ plan: FeaturePlan) -> Data {
        file(plan, steps: """
        [{"id": "1", "title": "Theme switch", "questions": [
            {"question": "Where does the switch go?", "prediction": "Settings page", "choices": ["Toolbar", "Settings page", "  "]},
            {"question": "Follow the system setting?", "prediction": "Yes"}]},
         {"id": "2", "title": "Dark palette"}]
        """)
    }

    @Test func eachStepCarriesItsQuestionsWithPredictions() throws {
        let parsed = FeaturePlans.parse(questionFile(plan()), written: asked)
        #expect(parsed.isUsable)
        let questions = try #require(parsed.steps[0].questions)
        #expect(questions.count == 2 && questions[0].prediction == "Settings page" && questions[0].choices == ["Toolbar", "Settings page"])
        #expect(questions[0].options == ["Settings page", "Toolbar"], "the prediction first, no repeats")
        #expect(parsed.steps[1].questions == nil)
    }

    @Test func aQuestionNeedsAPredictionAndAFewOnly() {
        let missing = FeaturePlans.parse(file(plan(), steps: """
        [{"id": "1", "title": "a", "questions": [{"question": "Which?"}]}]
        """), written: asked)
        #expect(!missing.isUsable && missing.problems.contains { $0.contains("without a prediction") })
        let many = (1...4).map { #"{"question": "Q\#($0)?", "prediction": "P"}"# }.joined(separator: ",")
        let tooMany = FeaturePlans.parse(file(plan(), steps: #"[{"id": "1", "title": "a", "questions": [\#(many)]}]"#), written: asked)
        #expect(tooMany.problems.contains { $0.contains("more than 3 questions") })
    }

    @Test func answersReplacePredictionsAndReachTheTask() throws {
        var plan = plan()
        plan = try #require(FeaturePlans.applyFiles([FeaturePlans.parse(questionFile(plan), written: asked)], to: [plan]).plans.first)
        let answered = FeaturePlans.applyAnswers([FeaturePlans.answerKey(step: "1", index: 0): "Toolbar",
                                                  FeaturePlans.answerKey(step: "1", index: 1): "yes"], to: plan)
        let questions = try #require(answered.steps[0].questions)
        #expect(questions[0].answer == "Toolbar" && questions[0].outcome == "Toolbar")
        #expect(questions[1].answer == nil && questions[1].outcome == "Yes", "repeating the prediction keeps it")
        #expect(FeaturePlans.questionCount(answered) == (2, 1))
        let lines = try #require(answered.steps[0].decisionLines)
        #expect(lines.contains("The person decided: Toolbar") && lines.contains("Go with the prediction") && lines.contains("Yes"))

        let folder = FileManager.default.temporaryDirectory.appending(path: "fd-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try PlanWorkspace.save(answered, folder: folder.path)
        let task = try String(contentsOf: folder.appending(path: PlanWorkspace.path(answered) + "/tasks/task-1.md"), encoding: .utf8)
        #expect(task.contains("## Decisions") && task.contains("The person decided: Toolbar"))
        #expect(PlanWorkspace.taskPrompt(answered, step: answered.steps[0], run: UUID()).contains("Follow the task file's Decisions"))
        #expect(FeaturePlans.reviseMessage(answered, note: "").contains("Where does the switch go? → Toolbar"))
        #expect(FeaturePlans.executeMessage(answered, note: nil).contains("step 1: Follow the system setting? → Yes"))
    }

    @Test func aRevisionKeepsAnswersToTheSameQuestion() throws {
        var plan = plan()
        plan = try #require(FeaturePlans.applyFiles([FeaturePlans.parse(questionFile(plan), written: asked)], to: [plan]).plans.first)
        plan = FeaturePlans.applyAnswers([FeaturePlans.answerKey(step: "1", index: 0): "Toolbar"], to: plan)
        plan.phase = .planning
        plan.requestedAt = asked.addingTimeInterval(60)
        let revised = FeaturePlans.parse(questionFile(plan), written: asked.addingTimeInterval(90))
        let ready = try #require(FeaturePlans.applyFiles([revised], to: [plan]).plans.first)
        #expect(ready.steps[0].questions?[0].answer == "Toolbar" && ready.steps[0].questions?[1].answer == nil)
    }

    @Test func thePlanPromptAsksForPredictionsPerStep() {
        let plan = plan()
        let prompt = FeaturePlans.planPrompt(plan, issue: nil, product: Product(name: "Acme"))
        #expect(prompt.contains("\"prediction\"") && prompt.contains("no one watching") && prompt.contains("0 to 3 questions"))
    }

    @Test func superpowersRulesGoOnlyToThePlanningPhase() {
        let plan = plan()
        let product = Product(name: "Acme")
        let planning = FeaturePlans.planPrompt(plan, issue: nil, product: product)
        let rules = [FeaturePlans.planningReadRule, FeaturePlans.planningStepRule, FeaturePlans.planningSelfReview]
        #expect(rules.allSatisfy { planning.contains($0) })
        #expect(rules.dropFirst().allSatisfy { PlanWorkspace.importInstructions.contains($0) })
        let executing = FeaturePlans.executePrompt(plan, note: nil, product: product) + FeaturePlans.executeMessage(plan, note: nil)
        #expect(!rules.contains { executing.contains($0) })
    }

    @Test func plansSavedBeforeQuestionsLoad() throws {
        let data = try JSONEncoder().encode(FeaturePlan.Step(id: "1", title: "a"))
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "questions")
        let step = try JSONDecoder().decode(FeaturePlan.Step.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(step.questions == nil && step.decisionLines == nil)
    }

    @Test func demoPlansAreLabelledDemo() {
        let lumen = DemoFixtures.products().first { $0.slug == "lumen" }
        #expect(lumen?.isDemo == true && lumen?.plans?.contains { $0.phase == .ready } == true)
    }
}
