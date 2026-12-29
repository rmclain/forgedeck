import Foundation

// Starter kits: a kickoff prompt, the skills to build it with, and well-known projects to learn from, for a kind of
// project ForgeDeck knows well. Picking one fills the kickoff prompt from the person's idea and writes the kit's
// skills to .forgedeck/skills.json, so they wait on the Plans tab to be installed before the plan starts. Nothing
// installs until the person presses Install. The prompt stays editable: a kit is a starting point, not a contract.
// The kits themselves are in StarterKitCatalog.swift.

public struct StarterKit: Identifiable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case apps = "Apps", web = "Web", ai = "AI", games = "Games"
    }

    /// A well-known GitHub project the agent reads before it plans: for its structure and conventions, not to copy.
    public struct Reference: Hashable, Sendable {
        public var repo: String
        public var why: String
        public var url: String { "https://github.com/\(repo)" }
        public init(_ repo: String, _ why: String) {
            self.repo = repo
            self.why = why
        }
    }

    /// One way to design the project's interface: a design skill, and what it asks of the agent.
    public struct Design: Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        /// One line, so the person can tell the choices apart.
        public var summary: String
        public var skill: ProposedSkill
        /// Goes into the kickoff prompt in place of `{design}`.
        public var guidance: String
    }

    public var id: String
    public var title: String
    public var summary: String
    public var category: Category
    public var stack: [String]
    /// Programs the build will want. Shown as a hint; a missing one does not block the kit.
    public var tools: [String]
    /// The kickoff prompt. `{name}`, `{idea}`, `{references}`, and `{design}` are replaced.
    public var prompt: String
    /// Written to `.forgedeck/skills.json`, where the Skills card offers them. Every entry passes `SkillSuggestions.check`.
    public var skills: [ProposedSkill]
    public var references: [Reference]
    /// Design skills to choose from. The first is the default. Empty: the kit has no design choice.
    public var designs: [Design]
    /// The design chosen, once `choosing(design:)` has applied it.
    public private(set) var chosenDesign: String?

    public init(id: String, title: String, summary: String, category: Category, stack: [String], tools: [String], prompt: String,
                skills: [ProposedSkill], references: [Reference] = [], designs: [Design] = []) {
        self.id = id
        self.title = title
        self.summary = summary
        self.category = category
        self.stack = stack
        self.tools = tools
        self.prompt = prompt
        self.skills = skills
        self.references = references
        self.designs = designs
    }

    public static func find(_ id: String?) -> StarterKit? { all.first { $0.id == id } }

    /// Words that name a kit's engine or platform. Only distinctive names: a match is a strong hint, never a guess.
    static let platformWords: [String: [String]] = [
        "roblox-game": ["roblox", "luau", "rojo", "obby"],
        "unity-game": ["unity", "c#"],
        "unreal-game": ["unreal", "unreal engine", "ue5"],
        "godot-game": ["godot", "gdscript"],
        "phaser-game": ["phaser"],
        "threejs-game": ["three.js", "threejs", "react three fiber"],
        "game-anything": ["game-anything", "game anything"],
        "wordpress-plugin": ["wordpress"],
        "mobile-app": ["react native"],
        "mac-app": ["macos", "mac app", "menu bar app", "swiftui"],
        "blood-app": ["blood-lang", "blood language", "blood-lang.org", "package.blood", "in blood", "using blood"],
    ]

    /// The kit the text names when it is not this one: an idea that says "for Roblox" with the Unity kit picked.
    /// nil when the text names this kit's platform too, or no other kit's.
    public func platformMismatch(in text: String) -> StarterKit? {
        let lower = text.lowercased()
        func names(_ id: String) -> Bool {
            (Self.platformWords[id] ?? []).contains { word in
                let escaped = NSRegularExpression.escapedPattern(for: word)
                return lower.range(of: "(^|[^a-z0-9])\(escaped)($|[^a-z0-9#])", options: .regularExpression) != nil
            }
        }
        guard !names(id) else { return nil }
        return Self.all.first { $0.id != id && names($0.id) }
    }

    public func design(_ id: String?) -> Design? { designs.first { $0.id == id } ?? designs.first }

    /// The kit with a design chosen: its skill joins the kit's skills, and its guidance goes into the prompt.
    /// A kit without designs comes back as it is.
    public func choosing(design id: String?) -> StarterKit {
        guard let design = design(id) else { return self }
        var kit = self
        kit.chosenDesign = design.id
        kit.skills = [design.skill] + skills.filter { $0.name != design.skill.name }
        kit.prompt = prompt.replacingOccurrences(of: "{design}", with: "## Design: \(design.title)\n\(design.guidance)")
        return kit
    }

    /// The kickoff prompt for one project.
    public func kickoff(name: String, idea: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let idea = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        // A kit with designs and none chosen gets the default.
        let kit = designs.isEmpty || chosenDesign != nil ? self : choosing(design: nil)
        return kit.prompt.replacingOccurrences(of: "{name}", with: name.isEmpty ? "The project" : name)
            .replacingOccurrences(of: "{idea}", with: idea.isEmpty ? "(Not described yet. Ask me what it is before you plan.)" : idea)
            .replacingOccurrences(of: "{references}", with: referencesSection)
            .replacingOccurrences(of: "{design}", with: "")
            + "\n\n" + platformCheck
    }

    /// The last line of every kit's prompt: the kit decides the platform, so a different one named in the idea is a question, not a choice.
    var platformCheck: String {
        "Before you plan: this prompt is for a \(title) (\(stack.joined(separator: ", "))). If my idea or attached files name a different engine, "
            + "platform, or language, stop and ask me which one I mean. Don't mix the two, and don't install skills or tools for the other one."
    }

    var referencesSection: String {
        guard !references.isEmpty else { return "" }
        return """
        ## Projects to learn from
        Read these before you plan, on GitHub or as a shallow clone in a temporary folder outside this project. Take \
        their structure and conventions, not their code wholesale, and check a project's license before you copy anything. \
        Versions named in this prompt were current in December 2026: check the current stable versions before you pin any.
        """ + "\n" + references.map { "- \($0.repo) (\($0.url)): \($0.why)" }.joined(separator: "\n")
    }

    /// The `.forgedeck/skills.json` the kit writes, in the format the agent's suggestions use.
    public var skillsFile: Data? {
        let skills = designs.isEmpty || chosenDesign != nil ? skills : choosing(design: nil).skills
        guard !skills.isEmpty else { return nil }
        struct File: Encodable { var skills: [ProposedSkill] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(File(skills: skills))
    }

    /// Counted with the design skill, when the kit has a design choice.
    public var skillCount: String {
        let count = skills.count + (designs.isEmpty || chosenDesign != nil ? 0 : 1)
        return "\(count) skill\(count == 1 ? "" : "s")"
    }
}
