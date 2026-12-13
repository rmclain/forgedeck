import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct SkillSuggestionsTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "fd-skills-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appending(path: ".forgedeck"), withIntermediateDirectories: true)
        return url
    }

    private func product(at folder: URL) -> Product {
        var product = Product(name: "Acme")
        var checkout = LocalCheckout()
        checkout.name = "acme"
        checkout.path = folder.path
        product.checkouts = [checkout]
        return product
    }

    @Test func readsSkillsAndPluginsAndChecksEach() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let json = """
        {"skills": [
          {"name": "design-review", "repo": "example/skills", "why": "Reviews screens"},
          {"name": "tester", "plugin": "tester", "marketplace": "example/plugins", "includes": ["skills", "hooks"]},
          {"name": "bad name", "repo": "not a repo"},
          {"name": "both", "repo": "example/skills", "marketplace": "claude-plugins-official"}
        ]}
        """
        try Data(json.utf8).write(to: folder.appending(path: SkillSuggestions.relativePath))
        let file = SkillSuggestions.read(product(at: folder))
        #expect(file.errors.isEmpty && file.entries.count == 4)
        let checked = file.entries.map(SkillSuggestions.check)
        #expect(checked[0].isValid && !checked[0].entry.isPlugin && !checked[0].runsCode)
        #expect(checked[1].isValid && checked[1].entry.isPlugin && checked[1].runsCode)
        #expect(checked[2].problems.count == 2)
        #expect(!checked[3].isValid)
        #expect(checked[0].entry.link == "https://github.com/example/skills")
    }

    @Test func aBrokenFileSaysWhatItNeeds() {
        let result = SkillSuggestions.parse(Data("{\"plugins\": []}".utf8))
        #expect(result.entries.isEmpty && result.error?.contains("\"skills\"") == true)
    }

    @Test func chosenAndTurnedDownSuggestionsAreNotOfferedAgain() {
        var product = Product(name: "Acme")
        product.agentSkills = [AgentSkill(id: "kept", repo: "example/skills"),
                               AgentSkill(id: "no", repo: "example/skills", isActive: false, isDismissed: true)]
        let entries = ["kept", "no", "new"].map { ProposedSkill(name: $0, repo: "example/skills") }
        #expect(SkillSuggestions.suggestions(for: product, entries: entries).map(\.id) == ["new"])
    }

    @Test func onlyActiveSkillsAreNamedInThePrompt() {
        var product = Product(name: "Acme")
        #expect(SkillSuggestions.promptLine(for: product) == nil)
        product.agentSkills = [AgentSkill(id: "design-review", repo: "example/skills", why: "screens"),
                               AgentSkill(id: "off", repo: "example/skills", isActive: false),
                               AgentSkill(id: "no", repo: "example/skills", isActive: true, isDismissed: true)]
        let line = SkillSuggestions.promptLine(for: product) ?? ""
        #expect(line.contains("design-review (screens)") && !line.contains("off") && !line.contains("no"))
        #expect(SkillSuggestions.activeNames(product) == ["design-review"])
    }

    @Test func pluginInstallIsProjectScopeWithoutAutoConfirm() {
        let byName = SkillSuggestions.installArguments(plugin: "tester", marketplace: "claude-plugins-official")
        #expect(byName == ["plugin", "install", "tester@claude-plugins-official", "--scope", "project"])
        let byRepo = SkillSuggestions.installArguments(plugin: "tester", marketplace: "example/plugins")
        #expect(byRepo == ["plugin", "install", "tester", "--marketplace", "example/plugins", "--scope", "project"])
        #expect(!(byName + byRepo).contains("user"))
        #expect(!(byName + byRepo).contains("-y") && !(byName + byRepo).contains("--yes"))
    }

    @Test func readsInstalledPluginsAndSkillFolders() throws {
        let list = #"[{"id": "tester@example", "enabled": true}, {"id": "off@example", "enabled": false}, {"id": "plain@x"}]"#
        #expect(SkillSuggestions.installedPlugins(fromListJSON: Data(list.utf8)) == ["tester", "plain"])
        let home = try folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let skill = home.appending(path: ".claude/skills/design-review")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data("---\nname: design-review\n---".utf8).write(to: skill.appending(path: "SKILL.md"))
        try FileManager.default.createDirectory(at: home.appending(path: ".agents/skills/empty"), withIntermediateDirectories: true)
        #expect(SkillSuggestions.installedSkills(home: home) == ["design-review"])
    }

    @Test func aProjectLoadsItsOwnPluginsAndTheUsersButNotAnotherProjects() {
        let list = """
        [{"id": "mine@m", "scope": "project", "projectPath": "/Users/me/Projects/acme/", "enabled": false},
         {"id": "private@m", "scope": "local", "projectPath": "/Users/me/Projects/acme"},
         {"id": "other@m", "scope": "project", "projectPath": "/Users/me/Projects/other", "enabled": true},
         {"id": "everywhere@m", "scope": "user", "enabled": true},
         {"id": "off@m", "scope": "user", "enabled": false}]
        """
        let rows = SkillSuggestions.pluginRows(fromListJSON: Data(list.utf8))
        #expect(SkillSuggestions.installedPlugins(rows, folders: ["/Users/me/Projects/acme"]) == ["mine", "private", "everywhere"])
        #expect(SkillSuggestions.installedPlugins(rows, folders: ["/Users/me/Projects/third"]) == ["everywhere"])
    }

    @Test func aProjectsSkillsAreItsOwnFolderAndTheUsers() throws {
        let home = try folder(), project = try folder()
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: project) }
        for (root, name) in [(home, "user-skill"), (project, "project-skill")] {
            let skill = root.appending(path: ".claude/skills/\(name)")
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try Data("---\nname: \(name)\n---".utf8).write(to: skill.appending(path: "SKILL.md"))
        }
        #expect(SkillSuggestions.installedSkills(home: home, project: project) == ["user-skill", "project-skill"])
        #expect(SkillSuggestions.installedSkills(home: home, project: nil) == ["user-skill"])
    }

    @Test func aSkillInstalledForAProjectLandsInItsFolderOnly() throws {
        let home = try folder(), project = try folder(), clone = try folder()
        defer { for url in [home, project, clone] { try? FileManager.default.removeItem(at: url) } }
        let source = clone.appending(path: "skills/tester")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("---\nname: tester\n---".utf8).write(to: source.appending(path: "SKILL.md"))
        let found = try #require(AgentSkills.discover(in: clone).first)
        // The app passes the project folder as the root: `.claude/skills` inside it is the project's own skills folder.
        try AgentSkills.install(found, from: clone, repository: "example/skills", commit: "abc", target: .claude, home: project)
        #expect(FileManager.default.fileExists(atPath: project.appending(path: ".claude/skills/tester/SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".claude/skills/tester").path))
        #expect(SkillTarget.claude.projectFolder == ".claude/skills" && SkillTarget.agents.projectFolder == ".agents/skills")
    }

    @Test func thePromptSaysInstallsStayInTheProject() {
        let line = SkillSuggestions.knownLines(Product(name: "Acme"), installedSkills: [], installedPlugins: []).joined(separator: "\n")
        #expect(line.contains("this project only") && line.contains("Never install anything for every project"))
    }

    @Test func olderProductsLoadWithoutSkills() throws {
        let data = try JSONEncoder().encode(Product(name: "Acme"))
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "agentSkills")
        let product = try JSONDecoder().decode(Product.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(product.agentSkills == nil)
    }

    @Test func choosingSomeSkillsReviewsTheRestOfTheList() throws {
        var product = Product(name: "Acme")
        let first = ["design-review", "tester", "docs"].map { ProposedSkill(name: $0, repo: "example/skills") }
        #expect(SkillSuggestions.toReview(for: product, entries: first).count == 3)

        // Choosing one: the leftovers stay suggested on the card but no longer wait for review.
        product.agentSkills = [first[0].skill]
        SkillSuggestions.markReviewed(&product, entries: first)
        #expect(SkillSuggestions.suggestions(for: product, entries: first).map(\.entry.name) == ["tester", "docs"])
        #expect(SkillSuggestions.toReview(for: product, entries: first).isEmpty)

        // A later suggestion stays on the card but never asks for review again: skills were settled once.
        let later = first + [ProposedSkill(name: "perf", repo: "example/skills")]
        #expect(SkillSuggestions.toReview(for: product, entries: later).isEmpty)
        #expect(SkillSuggestions.suggestions(for: product, entries: later).map(\.entry.name).contains("perf"))

        // Older files have no reviewed list and decode unchanged.
        let data = try JSONEncoder().encode(Product(name: "Old"))
        #expect(try JSONDecoder().decode(Product.self, from: data).skillsReviewed == nil)
    }

    @Test func skillsAreReviewedOnlyBeforeAProductHasSkillsOrMovesOn() {
        let entries = ["tester", "docs"].map { ProposedSkill(name: $0, repo: "example/skills") }
        // A new product's first suggestions ask for review.
        #expect(SkillSuggestions.toReview(for: Product(name: "Fresh"), entries: entries).count == 2)

        // Already has a skill, even from before the reviewed list existed: no review.
        var withSkills = Product(name: "Old")
        withSkills.agentSkills = [ProposedSkill(name: "lint", repo: "example/skills").skill]
        #expect(SkillSuggestions.toReview(for: withSkills, entries: entries).isEmpty)

        // Past the step: it has a plan.
        var planned = Product(name: "Planned")
        planned.plans = [FeaturePlan(request: "Dark mode")]
        #expect(SkillSuggestions.toReview(for: planned, entries: entries).isEmpty)
    }

    @Test func aPluginChosenByItsPluginNameIsNotSuggestedAgain() {
        var product = Product(name: "Acme")
        let entry = ProposedSkill(name: "swift-review", plugin: "swift-reviewer", marketplace: "example/plugins")
        product.agentSkills = [AgentSkill(id: "swift-reviewer", marketplace: "installed")]
        #expect(SkillSuggestions.suggestions(for: product, entries: [entry]).isEmpty)
    }
}
