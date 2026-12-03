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

    @Test func theCritiqueSaysWhatItFoundInWords() {
        var critique = PlanCritique(status: .running, critic: "codex", lens: .game, focuses: [.gameplay, .security])
        #expect(critique.line == "Codex is reviewing the plan for Gameplay and Security")
        critique.status = .done
        critique.findings = [.init(severity: "important", title: "A", detail: "", focus: .gameplay),
                             .init(severity: "minor", title: "B", detail: "", focus: .security)]
        #expect(critique.line == "Codex suggests 2 changes for Gameplay and Security, 1 important")
        critique.findings?[0].used = true
        #expect(critique.open.count == 1)
        #expect(PlanCritiques.note(critique.findings![1], critic: "codex").hasPrefix("Codex's Security review: B."))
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
