import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct StarterKitsTests {
    @Test func everyKitHasUsableSkillsAndAPrompt() {
        #expect(Set(StarterKit.all.map(\.id)).count == StarterKit.all.count)
        for kit in StarterKit.all {
            #expect(!kit.skills.isEmpty && kit.skills.count <= SkillSuggestions.maxEntries, "\(kit.id)")
            #expect(Set(kit.skills.map(\.name)).count == kit.skills.count, "\(kit.id) names a skill twice")
            for skill in kit.skills {
                let checked = SkillSuggestions.check(skill)
                #expect(checked.isValid, "\(kit.id) › \(skill.name): \(checked.problems)")
                #expect(!(skill.why ?? "").isEmpty, "\(kit.id) › \(skill.name) says why")
            }
            #expect(kit.prompt.contains("{name}") && kit.prompt.contains("{idea}"), "\(kit.id)")
            #expect(kit.prompt.count < PlanWorkspace.maxBriefCharacters)
        }
    }

    @Test func theKitsUseTheSkillsTheyWereMadeFrom() {
        let mac = StarterKit.find("mac-app")
        #expect(mac?.skills.contains { $0.plugin == "bama" && $0.marketplace == "daveebbelaar/bama" } == true)
        // The Mac kit asks for updates the way ForgeDeck does them.
        #expect(mac?.prompt.contains("releases/latest") == true && mac?.prompt.contains("TeamIdentifier") == true)
        let roblox = StarterKit.find("roblox-game")
        #expect(roblox?.skills.filter { $0.repo == "AshExplained/roblox-skills" }.isEmpty == false)
        #expect(Set(roblox?.skills.filter { $0.repo == "gamedev-skills/awesome-gamedev-agent-skills" }.map(\.name) ?? []) == ["roblox-luau", "roblox-ui"])
    }

    @Test func theKickoffFillsTheNameAndTheIdea() {
        let kit = StarterKit.find("roblox-game")!
        let text = kit.kickoff(name: " Island Tycoon ", idea: " Build a resort. ")
        #expect(text.hasPrefix("# Island Tycoon: a Roblox game") && text.contains("\nBuild a resort.\n"))
        #expect(!text.contains("{name}") && !text.contains("{idea}"))
        #expect(kit.kickoff(name: "", idea: "").contains("Ask me what it is"))
    }

    @Test func theSkillsFileIsTheOneTheSkillsCardReads() throws {
        for kit in StarterKit.all {
            let parsed = SkillSuggestions.parse(try #require(kit.skillsFile))
            #expect(parsed.error == nil && parsed.entries == kit.skills, "\(kit.id)")
        }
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
