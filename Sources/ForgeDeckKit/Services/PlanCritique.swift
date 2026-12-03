import Foundation

// The experience critic. When a plan is ready, another agent reads it the way the people who will use the product
// would: players for a game, users for an app or a site, developers for an API or a command line tool. The plan's own
// agent already covers the code; the critic looks for what the plan leaves out for those people, and writes one file.
// The person turns findings into steps or notes before approving; nothing changes on its own.

/// What kind of product it is. It picks the critic's lens and says what the product is in the agent's context.
public enum ProductKind: String, CaseIterable, Codable, Sendable {
    case game, webApp, saas, mobileApp, macApp, plugin, api, library, cli, aiTool, content, other

    public var title: String {
        switch self {
        case .game: "Game"
        case .webApp: "Website or web app"
        case .saas: "SaaS"
        case .mobileApp: "Mobile app"
        case .macApp: "Mac or desktop app"
        case .plugin: "Plugin or extension"
        case .api: "API or service"
        case .library: "Library or SDK"
        case .cli: "Command line tool"
        case .aiTool: "AI agent or tool"
        case .content: "Content site"
        case .other: "Other"
        }
    }

    /// Who the critic speaks for.
    public var audience: String {
        switch self {
        case .game: "players"
        case .api, .library, .cli: "developers"
        case .plugin: "site owners and their visitors"
        case .content: "readers"
        case .saas: "customers"
        default: "users"
        }
    }

    /// The critic's name, as the plan shows it.
    public var criticTitle: String {
        switch self {
        case .game: "Player experience"
        case .api, .library, .cli: "Developer experience"
        case .content: "Reader experience"
        default: "User experience"
        }
    }

    /// What the critic checks the plan against.
    public var focus: [String] {
        switch self {
        case .game:
            ["The core loop: what the player does again and again, and whether it is fun from the first minute",
             "The first session: onboarding, what the player understands without text, and the first win",
             "Feel and feedback: input response, animation, sound, camera, and hit or reward feedback",
             "Difficulty and progression: pacing, rewards, goals for the next session, and reasons to come back",
             "Fairness: monetization that respects the player, and nothing that feels pay-to-win or punishing",
             "Controls and platforms: touch, gamepad, keyboard, small screens, and low-end devices",
             "Social moments: playing with friends, sharing, and what makes a player tell someone"]
        case .webApp, .saas:
            ["The first visit: what someone sees first, the empty states, and the shortest path to value",
             "The main task in the fewest steps, and what happens when a step fails",
             "Errors, loading, slow networks, and undo: the person never loses work or gets stuck",
             "Accessibility: keyboard use, focus, contrast, screen readers, and reduced motion",
             "Narrow screens and touch",
             "Copy: words a newcomer understands, and buttons that say what they do",
             "Trust: pricing, data, sign-up and sign-in friction, and emails the person gets"]
        case .mobileApp:
            ["The first launch: permission prompts asked at the moment they make sense, and onboarding",
             "Platform conventions: navigation, gestures, safe areas, and system text sizes",
             "Offline and poor connections, and what the person sees while waiting",
             "Touch targets, one-handed use, and accessibility",
             "Notifications that help instead of nag",
             "Errors and undo: the person never loses work"]
        case .macApp:
            ["Mac conventions: the menu bar, keyboard shortcuts, windows, Settings, and undo",
             "The first launch and the empty states",
             "Errors and recovery: the person never loses work",
             "Accessibility: VoiceOver, keyboard navigation, contrast, and reduced motion",
             "Light and dark appearance, and window sizes"]
        case .plugin:
            ["Setup: defaults that work, settings in plain words, and what the person sees right after installing",
             "The host's conventions, and conflicts with other plugins or themes",
             "What visitors see, including on slow sites and narrow screens",
             "Accessibility of anything shown to visitors",
             "Updates and uninstalling: nothing breaks and nothing is left behind"]
        case .api, .library, .cli:
            ["The first five minutes: install, the first call or command, and a working example",
             "Naming and defaults that do the expected thing",
             "Errors that say what went wrong and what to do next",
             "Docs, help output, and examples that match the code",
             "Breaking changes, versioning, and a path to upgrade"]
        case .aiTool:
            ["Expectations: what the person thinks it can do, and what it says when it can't",
             "Waiting: progress while the model works, and stopping or cancelling",
             "Wrong or partial answers: how the person notices and recovers",
             "Control: approving actions before they happen, and undo",
             "Cost and limits the person can see before they hit them"]
        case .content:
            ["Finding things: navigation, search, and where a reader goes next",
             "Readability: type, length, images, and narrow screens",
             "Speed on slow connections",
             "Accessibility: headings, alt text, contrast",
             "Sharing and search previews"]
        case .other:
            ["The first use and the main task",
             "Errors and recovery",
             "Accessibility",
             "Words the person understands"]
        }
    }

    /// A guess from the product's stack, tags, components, and how it was started. The person can set it instead.
    public static func guess(_ product: Product) -> ProductKind {
        let words = ([product.genesis?.starter ?? "", product.genesis?.preference ?? "", product.genesis?.approvedStack ?? "", product.genesis?.idea ?? ""]
                     + product.stack + product.tags + product.components.map(\.kind.title))
            .joined(separator: " ").lowercased()
        func has(_ any: [String]) -> Bool { any.contains { words.contains($0) } }
        if has(["roblox", "luau", "unity", "godot", "phaser", "unreal", "bevy", "game"]) { return .game }
        if has(["wordpress", "plugin", "extension", "shopify app"]) { return .plugin }
        if has(["ios", "android", "react native", "expo", "flutter", "mobile"]) { return .mobileApp }
        if has(["macos", "swiftui", "appkit", "electron", "tauri", "desktop"]) { return .macApp }
        if has(["mcp", "agent", "llm", "claude", "openai"]) { return .aiTool }
        if has(["saas", "stripe", "subscription"]) { return .saas }
        if has(["cli", "command line"]) { return .cli }
        if has(["sdk", "library", "package"]) { return .library }
        if has(["fastapi", "api", "service", "backend", "server"]) { return .api }
        if has(["blog", "docs", "content", "astro", "hugo", "jekyll"]) { return .content }
        if has(["next", "react", "vite", "web", "site", "vue", "svelte"]) { return .webApp }
        return .other
    }
}

extension Product {
    /// The kind the person set, else a guess.
    public var kind: ProductKind { productType.flatMap(ProductKind.init(rawValue:)) ?? ProductKind.guess(self) }
    /// True when the person chose the kind.
    public var kindIsSet: Bool { productType.flatMap(ProductKind.init(rawValue:)) != nil }
}

/// The critic's look at one plan, kept on the plan.
public struct PlanCritique: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case running, done, skipped }

    public struct Finding: Codable, Hashable, Sendable {
        /// "important" or "minor".
        public var severity: String
        public var title: String
        public var detail: String
        /// The step it belongs to, when it belongs to one.
        public var step: String?
        /// Set once the person added it to the plan (as a step or a note) or set it aside.
        public var used: Bool?

        public init(severity: String, title: String, detail: String, step: String? = nil) {
            self.severity = severity
            self.title = title
            self.detail = detail
            self.step = step
        }

        public var isImportant: Bool { severity.lowercased() == "important" }
    }

    public var status: Status
    /// The agent that critiques, by program name.
    public var critic: String
    /// The `ProductKind` it critiqued as.
    public var lens: String
    public var started: Date
    public var summary: String?
    public var findings: [Finding]?

    public init(status: Status, critic: String, lens: ProductKind, started: Date = .now) {
        self.status = status
        self.critic = critic
        self.lens = lens.rawValue
        self.started = started
    }

    public var kind: ProductKind { ProductKind(rawValue: lens) ?? .other }
    public var open: [Finding] { (findings ?? []).filter { $0.used != true } }

    /// One line for the plan sheet.
    public var line: String {
        let name = AgentCatalog.name(critic)
        switch status {
        case .running: return "\(name) is reading the plan as \(kind.audience) would"
        case .skipped: return summary ?? "Not critiqued"
        case .done:
            let all = findings ?? []
            let important = all.filter(\.isImportant).count
            if all.isEmpty { return "\(name) found nothing missing for \(kind.audience)" }
            return "\(name) found \(all.count) thing\(all.count == 1 ? "" : "s") for \(kind.audience)" + (important > 0 ? ", \(important) important" : "")
        }
    }
}

public enum PlanCritiques {
    static let maxFindings = 8
    /// A critic that writes nothing for this long is given up on.
    public static let timeout: TimeInterval = 30 * 60

    public static func path(_ plan: FeaturePlan) -> String { PlanWorkspace.path(plan) + "/critique.json" }

    /// The file the critic writes.
    struct File: Codable {
        var plan: UUID
        var summary: String?
        var findings: [PlanCritique.Finding]
    }

    /// The critic's first message. It reads the plan and the code, and writes one file; it changes nothing else.
    public static func prompt(_ plan: FeaturePlan, product: Product, kind: ProductKind) -> String {
        let folder = PlanWorkspace.path(plan)
        let steps = plan.steps.filter { !$0.isSkipped }.map { "\($0.id). \($0.title)" }.joined(separator: "\n")
        return """
        Critique ONE plan for \(product.name), a \(kind.title.lowercased()), as its \(kind.audience) would experience the result. \
        Change no code and no other file; you only write the critique file below.
        The plan: \u{201C}\(plan.name)\u{201D}. Read the brief at `\(folder)/brief.md` if it exists, the plan at `\(folder)/proposal.json` \
        (or `\(folder)/plan.json`), and as much of the code as you need to know what \(kind.audience) see today.
        Its steps:
        \(steps)

        Another agent already reviews the code of every task, so skip bugs, architecture, tests, and naming. Look only at the \
        experience of \(kind.audience). Check the plan against:
        \(kind.focus.map { "- " + $0 }.joined(separator: "\n"))

        Report what the plan leaves out or gets wrong for \(kind.audience), each as one finding a person can act on: \
        a missing step, or something a step should also do. Severity "important" when \(kind.audience) would clearly notice or be stuck; \
        otherwise "minor". At most \(maxFindings) findings, most important first; fewer is fine, and none is fine when the plan covers it. \
        Set "step" to the id of the step a finding belongs to, or leave it out for something that needs a step of its own.
        Write `\(path(plan))` as JSON, without Markdown fences:
        {"plan":"\(plan.id.uuidString)","summary":"One or two sentences: how the plan serves \(kind.audience).","findings":[{"severity":"important","title":"Short, like a step title","detail":"What is missing, why \(kind.audience) would notice, and how to check it is done","step":"2"}]}
        Then stop. Do not push, deploy, or touch GitHub issues.
        """
    }

    public enum Outcome: Hashable, Sendable {
        case none
        case critique(summary: String?, findings: [PlanCritique.Finding])
        case problem(String)
    }

    /// The critique file, checked like a review: a small regular file written since `since`, for this plan, with no secrets.
    public static func read(_ plan: FeaturePlan, folder: String, since: Date) -> Outcome {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: path(plan)),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let written = attrs[.modificationDate] as? Date, written >= since else { return .none }
        guard attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: url) else { return .problem("The critique file is not a small regular file.") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .problem("The critique file is not in the critique format.") }
        guard file.plan == plan.id else { return .problem("The critique file is for another plan.") }
        guard !Redactor.looksLikeSecret(String(decoding: data, as: UTF8.self)) else { return .problem("The critique file holds text that looks like a secret.") }
        let ids = Set(plan.steps.map(\.id))
        let findings = file.findings.prefix(maxFindings).compactMap { finding -> PlanCritique.Finding? in
            let title = finding.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let severity = finding.severity.lowercased() == "important" ? "important" : "minor"
            return PlanCritique.Finding(severity: severity, title: String(title.prefix(FeaturePlans.maxTitle)),
                                        detail: String(finding.detail.prefix(FeaturePlans.maxDetail)),
                                        step: finding.step.flatMap { ids.contains($0) ? $0 : nil })
        }
        return .critique(summary: file.summary.map { String($0.prefix(FeaturePlans.maxSummary)) }, findings: findings)
    }

    /// A finding as a note on its step, or for the whole plan.
    public static func note(_ finding: PlanCritique.Finding, critic: String) -> String {
        "\(AgentCatalog.name(critic))'s critique: \(finding.title). \(finding.detail)".trimmingCharacters(in: .whitespaces)
    }
}
