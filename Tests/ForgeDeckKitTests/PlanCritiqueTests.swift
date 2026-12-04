import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct PlanCritiqueTests {
    // MARK: Watching every agent session

    @Test func anAgentIsKnownByItsCommandOrTheProgramInTheShellsForeground() {
        #expect(SessionWatch.program(executable: "/Users/me/.local/bin/claude", foreground: nil) == "claude")
        #expect(SessionWatch.program(executable: "/bin/zsh", foreground: "codex") == "codex", "an agent typed into a shell tab")
        #expect(SessionWatch.program(executable: "/bin/zsh", foreground: "npm") == nil)
        #expect(SessionWatch.program(executable: "/bin/zsh", foreground: nil) == nil)
    }

    @Test func aSessionOutsideAPlanIsYourTurnWhenIdleNotMissingAReport() {
        let idle = SessionObservation(isRunning: true, tail: "Done. The tests pass.\n> ", idleSeconds: 120)
        #expect(SessionWatch.classify(idle) == .yourTurn)
        #expect(AgentState.yourTurn.needsPerson && AgentState.yourTurn.title == "Your turn")
        let busy = SessionObservation(isRunning: true, tail: "Deliberating… (27s)", idleSeconds: 2)
        #expect(SessionWatch.classify(busy) == .working)
        let asking = SessionObservation(isRunning: true, tail: "Do you want to make this edit to Shop.luau?\n❯ 1. Yes", idleSeconds: 60)
        guard case .waitingOnYou = SessionWatch.classify(asking) else { Issue.record("a permission prompt waits on you"); return }
        let limited = SessionObservation(isRunning: true, tail: "You've hit your usage limit · resets 5pm", idleSeconds: 60)
        guard case .outOfUsage = SessionWatch.classify(limited) else { Issue.record("a limit is out of usage"); return }
    }

    @Test func anAgentThePersonQuitIsNotWatched() {
        #expect(SessionWatch.classify(SessionObservation(isRunning: false, exitCode: 0, tail: "Bye", idleSeconds: 0)) == nil)
        // A limit stays visible after the agent exits, so the person sees why.
        let limited = SessionObservation(isRunning: false, exitCode: 1, tail: "Usage limit reached", idleSeconds: 0)
        guard case .outOfUsage = SessionWatch.classify(limited) else { Issue.record("a limit is out of usage"); return }
    }

    // MARK: Product type

    @Test func theKindIsGuessedFromTheStackUntilThePersonSetsIt() {
        var game = Product(name: "Wild Islands")
        game.stack = ["Roblox", "Luau", "Rojo"]
        #expect(game.kind == .game && !game.kindIsSet)
        var site = Product(name: "Tierbook")
        site.stack = ["Next.js", "React"]
        #expect(site.kind == .webApp)
        site.productType = ProductKind.saas.rawValue
        #expect(site.kind == .saas && site.kindIsSet)
        site.productType = "spaceship"   // a kind from a newer build
        #expect(site.kind == .webApp && !site.kindIsSet)
        #expect(Product(name: "Mystery").kind == .other)
    }

    @Test func eachKindHasALensForItsPeople() {
        #expect(ProductKind.game.criticTitle == "Player experience" && ProductKind.game.audience == "players")
        #expect(ProductKind.cli.criticTitle == "Developer experience")
        for kind in ProductKind.allCases { #expect(!kind.focus.isEmpty && !kind.title.isEmpty) }
    }

    @Test func aProductTypeSurvivesSavingAndAnOlderFileLoads() throws {
        var product = Product(name: "Game")
        product.productType = "game"
        let data = try JSONEncoder().encode(product)
        #expect(try JSONDecoder().decode(Product.self, from: data).productType == "game")
    }

    // MARK: Icon colors

    @Test func iconColorsHaveNames() {
        #expect(Monogram.colors.count == 12)
        #expect(Monogram.colorName(245) == "Blue" && Monogram.colorName(250) == "Blue")
        #expect(Monogram.colorName(5) == nil, "between presets has no name")
        #expect(Monogram.colorName(350) == "Pink")
    }

    // MARK: The critic

    @Test func theCriticPromptUsesTheProductsLensAndWritesOneFile() {
        var plan = FeaturePlan(request: "Trading")
        plan.steps = [FeaturePlan.Step(id: "1", title: "Trade UI")]
        let prompt = PlanCritiques.prompt(plan, product: Product(name: "Wild Islands"), kind: .game, focuses: PlanReviewFocus.defaults(for: .game))
        #expect(prompt.contains("players") && prompt.contains("core loop") && prompt.contains(PlanCritiques.path(plan)))
        #expect(prompt.contains("Change no code") && prompt.contains("skip bugs"))
    }

    @Test func eachReviewHasItsOwnChecklistAndTheirFindingsSayWhichReview() throws {
        #expect(PlanReviewFocus.defaults(for: .game) == [.gameplay, .experience])
        #expect(PlanReviewFocus.defaults(for: .plugin) == [.experience])
        #expect(PlanReviewFocus.security.checklist(.plugin).contains { $0.contains("nonces") })
        #expect(PlanReviewFocus.gameplay.checklist(.webApp).contains { $0.contains("core loop") })
        #expect(PlanReviewFocus.names([.security, .experience, .bestPractices]) == "Security, UI/UX and Best practices")
        for focus in PlanReviewFocus.allCases { #expect(!focus.checklist(.other).isEmpty && !focus.help(.other).isEmpty) }

        var plan = FeaturePlan(request: "Connect")
        plan.steps = [FeaturePlan.Step(id: "1", title: "Store the token")]
        let prompt = PlanCritiques.prompt(plan, product: Product(name: "AgentPress"), kind: .plugin, focuses: [.security, .bestPractices])
        #expect(prompt.contains("a security reviewer") && prompt.contains("capability checks") && prompt.contains("a way back"))
        #expect(!prompt.contains("skip bugs"), "a security or best-practices review looks at engineering")
        #expect(prompt.contains(#""focus":"security""#))

        let dir = try makeTempDir("review")
        defer { removeTemp(dir) }
        try write("""
        {"plan":"\(plan.id.uuidString)","findings":[
         {"focus":"security","severity":"important","title":"Check capabilities","detail":"Any logged-in user can connect.","step":"1"},
         {"focus":"gameplay","severity":"minor","title":"Not asked for","detail":"Goes to the first review."},
         {"severity":"minor","title":"No focus","detail":"Goes to the first review."}]}
        """, to: dir.appending(path: PlanCritiques.path(plan)))
        guard case .critique(_, let findings) = PlanCritiques.read(plan, folder: dir.path, since: .distantPast, focuses: [.security, .bestPractices]) else {
            Issue.record("not read"); return
        }
        #expect(findings.map(\.reviewFocus) == [.security, .security, .security])
    }

    @Test func aCritiqueFileIsCheckedBeforeItCounts() throws {
        let dir = try makeTempDir("critique")
        defer { removeTemp(dir) }
        var plan = FeaturePlan(request: "Trading")
        plan.steps = [FeaturePlan.Step(id: "1", title: "Trade UI"), FeaturePlan.Step(id: "2", title: "Trade server")]
        #expect(PlanCritiques.read(plan, folder: dir.path, since: .distantPast) == .none)
        let file = """
        {"plan":"\(plan.id.uuidString)","summary":"Solid server work, thin on feel.","findings":[
         {"severity":"IMPORTANT","title":"Show the trade's result","detail":"Players get no feedback when a trade lands.","step":"1"},
         {"severity":"meh","title":"Tutorial for trading","detail":"New players won't find it.","step":"9"},
         {"severity":"minor","title":"  ","detail":"empty title is dropped"}]}
        """
        try write(file, to: dir.appending(path: PlanCritiques.path(plan)))
        guard case .critique(let summary, let findings) = PlanCritiques.read(plan, folder: dir.path, since: .distantPast) else {
            Issue.record("not read"); return
        }
        #expect(summary == "Solid server work, thin on feel.")
        #expect(findings.count == 2)
        #expect(findings[0].isImportant && findings[0].step == "1")
        #expect(findings[1].severity == "minor" && findings[1].step == nil, "an unknown step id is dropped")
        // Written before the critique started: an older critique.
        #expect(PlanCritiques.read(plan, folder: dir.path, since: .now.addingTimeInterval(60)) == .none)
        // Another plan's file is refused.
        let other = FeaturePlan(request: "Other")
        try write(file, to: dir.appending(path: PlanCritiques.path(other)))
        guard case .problem = PlanCritiques.read(other, folder: dir.path, since: .distantPast) else { Issue.record("another plan's file counted"); return }
    }

    // MARK: Audit edits

    private func auditPlan() -> FeaturePlan {
        var plan = FeaturePlan(request: "Dark mode")
        plan.phase = .ready
        plan.steps = [FeaturePlan.Step(id: "1", title: "Variables"), FeaturePlan.Step(id: "2", title: "Palette", detail: "Old detail"),
                      FeaturePlan.Step(id: "3", title: "Switcher")]
        return plan
    }

    @Test func theAuditorIsToldHowToProposeEachKindOfEditAndWhereNewStepsGo() {
        var plan = auditPlan()
        plan.steps[0].doneAt = .now
        let prompt = PlanCritiques.prompt(plan, product: Product(name: "Lumen"), kind: .webApp, focuses: [.experience])
        for action in PlanCritique.Change.allCases { #expect(prompt.contains("\"\(action.rawValue)\"")) }
        #expect(prompt.contains("\"after\"") && prompt.contains("Use \"0\" to put it first") && prompt.contains("after the steps it needs"))
        #expect(prompt.contains("You do not make them") && prompt.contains("Never edit or remove a step marked done"))
        #expect(prompt.contains("1. Variables (done: leave it alone)") && prompt.contains("   Old detail"))
    }

    @Test func anAuditFileIsReadAsEditsAndBadOnesAreFixedOrDropped() throws {
        let dir = try makeTempDir("audit-edits")
        defer { removeTemp(dir) }
        var plan = auditPlan()
        plan.steps[0].doneAt = .now
        try write("""
        {"plan":"\(plan.id.uuidString)","findings":[
         {"severity":"important","action":"add","after":"1","title":"Add a preview","detail":"Why","newTitle":"Preview\\nthe theme","newDetail":"Shows it first"},
         {"severity":"minor","action":"edit","step":"2","title":"Step 2: contrast","detail":"Why","newDetail":"Check WCAG AA"},
         {"severity":"minor","action":"remove","step":"1","title":"Drop the done step","detail":"Not allowed"},
         {"severity":"minor","action":"edit","step":"9","title":"Edit a missing step","detail":"Becomes a new step","newTitle":"Docs"},
         {"severity":"minor","action":"add","after":"7","title":"Unknown place","detail":"Goes last"},
         {"severity":"minor","action":"note","step":"3","title":"Keyboard","detail":"Reachable by keyboard"},
         {"severity":"minor","title":"An old finding","detail":"Note on its step","step":"2"}]}
        """, to: dir.appending(path: PlanCritiques.path(plan)))
        let outcome = PlanCritiques.read(plan, folder: dir.path, since: .distantPast)
        guard case .critique(_, let findings) = outcome else { Issue.record("not read: \(outcome)"); return }
        #expect(findings.map(\.change) == [.add, .edit, .add, .add, .note, .note], "a removal of a done step is dropped")
        #expect(findings[0].after == "1" && findings[0].newTitle == "Preview the theme" && findings[0].step == nil)
        #expect(findings[1].step == "2" && findings[1].newTitle == nil && findings[1].newDetail == "Check WCAG AA")
        #expect(findings[2].newTitle == "Docs" && findings[2].step == nil)
        #expect(findings[3].after == nil && PlanCritiques.placement(findings[3], in: plan) == "at the end")
        #expect(PlanCritiques.placement(findings[0], in: plan) == "after step 1")
    }

    @Test func acceptingAnEditChangesThePlanWhereTheAuditorSaid() throws {
        let plan = auditPlan()
        let add = PlanCritique.Finding(severity: "minor", title: "Add a preview", detail: "Why", change: .add, after: "1", newTitle: "Preview", newDetail: "Shows it")
        guard case .success(let added) = PlanCritiques.apply(add, to: plan) else { Issue.record("not added"); return }
        #expect(added.steps.map(\.title) == ["Variables", "Preview", "Palette", "Switcher"] && added.steps[1].added == true && added.steps[1].detail == "Shows it")

        var started = plan
        started.steps[0].doneAt = .now
        let first = PlanCritique.Finding(severity: "minor", title: "Plan the copy", detail: "Why", change: .add, after: "0")
        guard case .success(let firstAdded) = PlanCritiques.apply(first, to: started) else { Issue.record("not added first"); return }
        #expect(firstAdded.steps.map(\.title) == ["Variables", "Plan the copy", "Palette", "Switcher"], "first among the steps not done yet")

        let edit = PlanCritique.Finding(severity: "minor", title: "Contrast", detail: "Why", step: "2", change: .edit, newDetail: "Check WCAG AA")
        guard case .success(let edited) = PlanCritiques.apply(edit, to: plan) else { Issue.record("not edited"); return }
        #expect(edited.steps[1].title == "Palette" && edited.steps[1].detail == "Check WCAG AA")

        let remove = PlanCritique.Finding(severity: "minor", title: "Drop", detail: "Why", step: "3", change: .remove)
        guard case .success(let removed) = PlanCritiques.apply(remove, to: plan) else { Issue.record("not removed"); return }
        #expect(removed.steps.map(\.id) == ["1", "2"])
        guard case .failure(let problem) = PlanCritiques.apply(remove, to: removed) else { Issue.record("removed twice"); return }
        #expect(problem == .missing)
        #expect(PlanCritiques.apply(PlanCritique.Finding(severity: "minor", title: "x", detail: "y", step: "1", change: .edit, newTitle: "New"), to: started) == .failure(.done))
        let note = PlanCritique.Finding(severity: "minor", title: "Keyboard", detail: "Reachable", step: "3", change: .note)
        #expect(PlanCritiques.apply(note, to: plan) == .success(plan), "a note goes into the note, not the steps")
    }

    @Test func anAuditFromBeforeEditsStillReadsAsNotesAndNewSteps() throws {
        let old = #"{"severity":"minor","title":"T","detail":"D","step":"2","used":false,"focus":"experience"}"#
        let finding = try JSONDecoder().decode(PlanCritique.Finding.self, from: Data(old.utf8))
        #expect(finding.change == .note && finding.stepTitle == "T")
        let loose = try JSONDecoder().decode(PlanCritique.Finding.self, from: Data(#"{"severity":"minor","title":"T","detail":"D"}"#.utf8))
        #expect(loose.change == .add && loose.stepDetail == "D")
    }

    @Test func theCritiqueSaysWhatItFoundInWords() {
        var critique = PlanCritique(status: .running, critic: "codex", lens: .game, focuses: [.gameplay, .security])
        #expect(critique.line == "Codex is auditing the plan for Gameplay and Security")
        critique.status = .done
        critique.findings = [.init(severity: "important", title: "A", detail: "", focus: .gameplay),
                             .init(severity: "minor", title: "B", detail: "", focus: .security)]
        #expect(critique.line == "Codex suggests 2 changes for Gameplay and Security, 1 important")
        critique.findings?[0].used = true
        #expect(critique.open.count == 1)
        #expect(PlanCritiques.note(critique.findings![1], critic: "codex").hasPrefix("Codex's Security audit: B."))
        // A critique saved by 0.18 has no focuses: it was a UI/UX review.
        var old = critique
        old.focuses = nil
        #expect(old.focusList == [.experience])
    }

    @Test func automaticCritiquesAreOffByDefaultAndTheOldAlwaysOnSettingIsIgnored() throws {
        let decoded = try JSONDecoder().decode(OverseerSettings.self, from: Data(#"{"reviewTasks":true,"critiquePlans":true}"#.utf8))
        #expect(!decoded.critiquePlans && !decoded.reviewTasks)
        var settings = OverseerSettings()
        settings.critiquePlans = true
        settings.reviewTasks = true
        let again = try JSONDecoder().decode(OverseerSettings.self, from: JSONEncoder().encode(settings))
        #expect(again.critiquePlans && again.reviewTasks)
    }
}
