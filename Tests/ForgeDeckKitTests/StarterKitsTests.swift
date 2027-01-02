import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct StarterKitsTests {
    @Test func everyKitHasUsableSkillsAndAPrompt() {
        #expect(Set(StarterKit.all.map(\.id)).count == StarterKit.all.count)
        for base in StarterKit.all {
            let choices = base.designs.isEmpty ? [base] : base.designs.map { base.choosing(design: $0.id) }
            for kit in choices {
                #expect(!kit.skills.isEmpty && kit.skills.count <= SkillSuggestions.maxEntries, "\(kit.id)")
                #expect(Set(kit.skills.map(\.name)).count == kit.skills.count, "\(kit.id) names a skill twice")
                for skill in kit.skills {
                    let checked = SkillSuggestions.check(skill)
                    #expect(checked.isValid, "\(kit.id) › \(skill.name): \(checked.problems)")
                    #expect(!(skill.why ?? "").isEmpty, "\(kit.id) › \(skill.name) says why")
                }
                let text = kit.kickoff(name: "Demo", idea: "An idea.")
                #expect(!text.contains("{") || !["{name}", "{idea}", "{references}", "{design}"].contains { text.contains($0) }, "\(kit.id)")
                #expect(text.count < PlanWorkspace.maxBriefCharacters)
            }
            #expect(base.prompt.contains("{name}") && base.prompt.contains("{idea}"), "\(base.id)")
            #expect(base.prompt.contains("{references}") == !base.references.isEmpty, "\(base.id) lists its references")
            #expect(base.prompt.contains("{design}") == !base.designs.isEmpty, "\(base.id) places its design")
            #expect(base.references.allSatisfy { UpdateChecker.isValidRepository($0.repo) && !$0.why.isEmpty }, "\(base.id)")
            #expect(Set(base.designs.map(\.id)).count == base.designs.count)
        }
        #expect(Set(StarterKit.all.map(\.category)) == Set(StarterKit.Category.allCases))
    }

    @Test func aDesignChoiceAddsItsSkillAndGuidance() throws {
        let base = try #require(StarterKit.all.first { $0.designs.count >= 3 })
        #expect(base.skillCount == "\(base.skills.count + 1) skills")
        for design in base.designs {
            let kit = base.choosing(design: design.id)
            #expect(kit.skills.first == design.skill && kit.skills.count == base.skills.count + 1)
            #expect(kit.kickoff(name: "A", idea: "B").contains("## Design: \(design.title)"))
            // Only the chosen design's skill goes into the file.
            let names = SkillSuggestions.parse(try #require(kit.skillsFile)).entries.map(\.name)
            #expect(names.contains(design.skill.name))
            #expect(base.designs.filter { $0.id != design.id }.allSatisfy { !names.contains($0.skill.name) })
        }
        // No choice made: the first design.
        #expect(base.kickoff(name: "A", idea: "B").contains("## Design: \(base.designs[0].title)"))
        #expect(base.choosing(design: "nope").chosenDesign == base.designs[0].id)
    }

    @Test func theReferencesGoIntoThePrompt() throws {
        let kit = try #require(StarterKit.all.first { !$0.references.isEmpty })
        let text = kit.kickoff(name: "A", idea: "B")
        #expect(text.contains("## Projects to learn from") && kit.references.allSatisfy { text.contains($0.url) })
    }

    @Test func theKitsUseTheSkillsTheyWereMadeFrom() {
        let mac = StarterKit.find("mac-app")
        #expect(mac?.skills.contains { $0.plugin == "bama" && $0.marketplace == "daveebbelaar/bama" } == true)
        // The Mac kit asks for updates the way ForgeDeck does them.
        #expect(mac?.prompt.contains("releases/latest") == true && mac?.prompt.contains("TeamIdentifier") == true)
        let roblox = StarterKit.find("roblox-game")
        // Fun first: design, genre, juice, and playtest skills from AshExplained; correctness from roblox-brain.
        #expect(roblox?.skills.filter { $0.repo == "AshExplained/roblox-skills" }.map(\.name)
            == ["roblox-game-ideas", "roblox-genre-patterns", "roblox-animation-audio-feedback", "roblox-playtest-qa"])
        #expect(roblox?.skills.filter { $0.repo == "TabooHarmony/roblox-brain" }.count == 8)
        // One Studio window per place: reuse an open one, never open a build output, and the rule lands in AGENTS.md.
        let robloxPrompt = roblox?.prompt ?? ""
        #expect(robloxPrompt.contains("## Studio windows") && robloxPrompt.contains("list_roblox_studios"))
        #expect(robloxPrompt.contains("Never open a second copy of an open place") && robloxPrompt.contains("`## Places` list"))
    }

    @Test func anIdeaForAnotherPlatformIsCaught() throws {
        let unity = try #require(StarterKit.find("unity-game")), roblox = try #require(StarterKit.find("roblox-game"))
        #expect(unity.platformMismatch(in: "Read through and create Wild Islands for Roblox.")?.id == "roblox-game")
        #expect(roblox.platformMismatch(in: "A tower defense game made in Unity with C#")?.id == "unity-game")
        #expect(roblox.platformMismatch(in: "An obby on Roblox, inspired by a Unity tutorial") == nil, "its own platform named too")
        #expect(roblox.platformMismatch(in: "A game about community and teamwork") == nil, "unity inside a word is not Unity")
        #expect(unity.platformMismatch(in: "A farming game with creatures to collect") == nil)
    }

    @Test func everyKickoffAsksBeforeMixingPlatforms() throws {
        for kit in StarterKit.all {
            let text = kit.kickoff(name: "X", idea: "Y")
            #expect(text.hasSuffix(kit.platformCheck) && text.contains("stop and ask me which one I mean"), "\(kit.id)")
            #expect(Set(kit.skills.map(\.name)).count == kit.skills.count, "\(kit.id) names one skill twice")
        }
    }

    @Test func theBloodKitUsesBloodsOwnSkillAndAsksBeforeInstalling() throws {
        let kit = try #require(StarterKit.find("blood-app"))
        #expect(kit.category == .apps && kit.skills.map(\.name) == ["blood"] && kit.skills[0].repo == "anomalyco/blood")
        let text = kit.kickoff(name: "Ledger", idea: "A fast log search tool")
        #expect(text.contains("ask me before you run its installer") && text.contains("https://blood-lang.org/install.sh"))
        #expect(text.contains("Load the `blood` skill before writing any Blood") && text.contains("blood pkg search"))
        #expect(text.contains("`blood test`, `blood check`, and `blood lint` pass"))
        // A Blood idea that names macOS is still a Blood idea; another kit's idea in Blood is a question.
        #expect(kit.platformMismatch(in: "A native macOS app in Blood with the ui package") == nil)
        #expect(StarterKit.find("ai-agent")?.platformMismatch(in: "A coding agent written in Blood")?.id == "blood-app")
        // An idea that is only about blood, the body fluid, is not taken for the language.
        #expect(StarterKit.find("mobile-app")?.platformMismatch(in: "A blood pressure tracker") == nil)
    }

    @Test func theRobloxKitIsLuauOnly() throws {
        let kit = try #require(StarterKit.find("roblox-game"))
        let text = kit.kickoff(name: "Islands", idea: "Islands")
        #expect(kit.skills.allSatisfy { $0.name.hasPrefix("roblox-") } && kit.skills.allSatisfy { !$0.isPlugin })
        #expect(text.contains("Not Unity") && text.contains("Rojo 7.7.1") && text.contains("--scope local"))
        // roblox-brain is the core library. A skill of the same name from another library would give conflicting advice.
        let brain = Set(kit.skills.filter { $0.repo == "TabooHarmony/roblox-brain" }.map(\.name))
        #expect(brain.isSuperset(of: ["roblox-tooling", "roblox-luau", "roblox-ui", "roblox-studio-mcp", "roblox-debugging", "roblox-data"]))
        #expect(!kit.skills.contains { ["EL4CTEO/roblox-skills", "gamedev-skills/awesome-gamedev-agent-skills"].contains($0.repo ?? "") })
        // The note that makes agents load the skills goes into both agent files; v2 names are ruled out.
        #expect(text.contains("Load every `roblox-*` skill that matches the task") && text.contains("`CLAUDE.md` and `AGENTS.md`"))
        #expect(text.contains("roblox-luau-core") && text.contains("--skill <name>"))
        // Every skill the prompt names is in the kit or offered as an add-on.
        for name in ["roblox-architecture", "roblox-networking", "roblox-security", "roblox-input"] { #expect(text.contains("`\(name)`")) }
        #expect(kit.skills.count <= 12, "the skills file holds at most 12")
    }

    @Test func theRobloxKitFindsTheFunBeforeTheToolchain() throws {
        let text = try #require(StarterKit.find("roblox-game")).kickoff(name: "Islands", idea: "Islands")
        // GAME.md and the skills note come first, then a greybox the agent plays and records, then the full toolchain.
        let design = try #require(text.range(of: "Write `GAME.md`")), greybox = try #require(text.range(of: "Greybox the core loop"))
        let toolchain = try #require(text.range(of: "the rest of the toolchain"))
        #expect(design.lowerBound < greybox.lowerBound && greybox.lowerBound < toolchain.lowerBound)
        #expect(text.contains("wait for my approval of `GAME.md`"))
        #expect(["character_navigation", "user_keyboard_input", "video_capture", "feel pass"].allSatisfy { text.contains($0) })
    }

    @Test func theGameAnythingKitFollowsItsGuidedWorkflow() throws {
        let kit = try #require(StarterKit.find("game-anything"))
        let text = kit.kickoff(name: "Graphs", idea: "Learn slope-intercept form")
        #expect(kit.category == .games && text.hasPrefix("# Graphs: a learning game made with Game-Anything"))
        #expect(text.contains("npx --yes game-anything@latest init") && text.contains("ga doctor --require-browser"))
        #expect(text.contains("--mode guided") && text.contains("ga spec-check . --lint") && text.contains("ga verify ."))
        #expect(text.contains("wait for my approval") && text.contains("don't run `ga publish`"))
        #expect(kit.skills.filter { $0.repo == "HKUDS/Game-Anything" }.map(\.name).contains("ga-guided"))
        #expect(kit.platformMismatch(in: "A Phaser game about fractions")?.id == "phaser-game")
        #expect(StarterKit.find("phaser-game")?.platformMismatch(in: "Made with Game-Anything")?.id == "game-anything")
    }

    @Test func theKickoffFillsTheNameAndTheIdea() {
        let kit = StarterKit.find("roblox-game")!
        let text = kit.kickoff(name: " Island Tycoon ", idea: " Build a resort. ")
        #expect(text.hasPrefix("# Island Tycoon: a Roblox game") && text.contains("\nBuild a resort.\n"))
        #expect(!text.contains("{name}") && !text.contains("{idea}"))
        #expect(kit.kickoff(name: "", idea: "").contains("Ask me what it is"))
    }

    @Test func theSkillsFileIsTheOneTheSkillsCardReads() throws {
        for base in StarterKit.all {
            let kit = base.choosing(design: nil)
            let parsed = SkillSuggestions.parse(try #require(base.skillsFile))
            #expect(parsed.error == nil && parsed.entries == kit.skills, "\(kit.id)")
        }
    }

    /// Agents ran a Mac app's whole self-test about four times per task; it belongs to the release.
    @Test func theMacAppKitRunsTheFullSelfTestOnlyForARelease() throws {
        let prompt = try #require(StarterKit.find("mac-app")).kickoff(name: "Daybook", idea: "A journal.")
        #expect(prompt.contains("`scripts/release.sh` runs the full self-test and publishes nothing unless it passes"))
        #expect(prompt.contains("tools/selftest.sh <area>") && prompt.contains("self-test areas you touched pass"))
        #expect(!prompt.contains("the tests and the self-test pass"))
    }

    @Test func aKitProjectGetsTheKitsSkillsAndStack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kit = StarterKit.find("mac-app")!
        var request = GenesisRequest(name: "Daybook", idea: "", parent: root.path, folder: "daybook", initializeGit: false,
                                     kickoff: kit.kickoff(name: "Daybook", idea: "A menu bar journal."))
        request.kit = kit
        let creation = try await ProjectGenesis.create(request, existing: [], runner: FakeRunner(result: ProcessResult(exitCode: 0)), git: nil)
        #expect(creation.wroteFiles.contains(SkillSuggestions.relativePath))
        let read = try #require(SkillSuggestions.read(folder: creation.path))
        #expect(read.error == nil && read.entries.map(\.name) == kit.skills.map(\.name))
        let product = ProjectGenesis.product(for: request, creation: creation, existing: [])
        #expect(product.stack == kit.stack && product.genesis == nil && product.tagline == "Daybook: a native macOS app")
        let suggestions = SkillSuggestions.suggestions(for: product, entries: read.entries)
        #expect(suggestions.count == kit.skills.count && suggestions.filter { !$0.isValid }.isEmpty)

        // Without a kickoff prompt the kit does nothing: a starter or an idea goes its own way.
        var plain = GenesisRequest(name: "Plain", idea: "x", parent: root.path, folder: "plain")
        plain.kit = kit
        #expect(ProjectGenesis.starterFiles(plain)[SkillSuggestions.relativePath] == nil)
        #expect(ProjectGenesis.product(for: plain, creation: creation, existing: []).stack.isEmpty)
    }
}
