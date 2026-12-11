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

/// What a plan review looks at. The person picks one or more when they ask for a review.
public enum PlanReviewFocus: String, CaseIterable, Codable, Sendable, Identifiable {
    case experience, gameplay, security, bestPractices

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .experience: "UI/UX"
        case .gameplay: "Gameplay"
        case .security: "Security"
        case .bestPractices: "Best practices"
        }
    }

    /// One line for the picker's help.
    public func help(_ kind: ProductKind) -> String {
        switch self {
        case .experience: "Reads the plan as \(kind.audience) would: first use, the main task, errors, accessibility, and words"
        case .gameplay: "Is it fun: the core loop, the first session, feel, progression, fairness, and reasons to come back"
        case .security: "Permissions, secrets, input handling, data exposure, abuse, and dependencies"
        case .bestPractices: "Fits the code that exists, step size and order, tests, rollback, errors, performance, and docs"
        }
    }

    /// Who the reviewer is for this focus.
    public func role(_ kind: ProductKind) -> String {
        switch self {
        case .experience: "the plan's \(kind.audience), and a UI/UX designer who speaks for them"
        case .gameplay: "a game designer and a player: is it fun, and will players come back"
        case .security: "a security reviewer"
        case .bestPractices: "a senior engineer who knows this codebase's conventions"
        }
    }

    /// What the reviewer checks the plan against for this focus.
    public func checklist(_ kind: ProductKind) -> [String] {
        switch self {
        case .experience:
            if kind == .game {
                return ["Menus, HUD, and readability on small screens and from a distance",
                        "The first session: what the player understands without text, and the first win",
                        "Controls on touch, gamepad, and keyboard, and feedback for every input",
                        "Accessibility: color, text size, motion, and audio cues",
                        "Words: labels and prompts a new player understands"]
            }
            return kind.focus
        case .gameplay:
            return ProductKind.game.focus
        case .security:
            var list = ["Who may do each new thing: authentication, roles, and permission checks on every action",
                        "Secrets: tokens, keys, and passwords never in code, logs, URLs, or client-side code",
                        "Input from people, files, and other services is validated, and output is escaped",
                        "Data exposure: what each person can read, privacy, and what is logged",
                        "Abuse: rate limits, replay, and automated misuse",
                        "Dependencies and anything downloaded or run at install"]
            switch kind {
            case .plugin: list.append("WordPress: nonces, capability checks, sanitizing on save, escaping on output, and prepared SQL")
            case .game: list.append("Cheating: the server decides outcomes, and nothing the client sends is trusted")
            case .api, .saas, .webApp: list.append("Sessions, CSRF, CORS, and tenant isolation")
            case .mobileApp, .macApp: list.append("Keychain for secrets, and permissions asked only when needed")
            case .aiTool: list.append("Prompt injection from content the tool reads, and approval before actions with side effects")
            default: break
            }
            return list
        case .bestPractices:
            return ["Fits the code that exists: its patterns, layers, and naming, instead of a parallel way",
                    "Step size and order: each step leaves the product working and can be checked on its own",
                    "Tests: what each step proves, and how",
                    "Data changes: migrations, old data, and a way back",
                    "Errors, timeouts, and retries, and what the person sees when something fails",
                    "Performance and cost at the size the product will reach",
                    "Docs, configuration, and what someone deploying it needs to know"]
        }
    }

    /// The reviews offered first for a product: gameplay and UI/UX for a game, UI/UX for anything else.
    public static func defaults(for kind: ProductKind) -> [PlanReviewFocus] {
        kind == .game ? [.gameplay, .experience] : [.experience]
    }

    /// Joins titles in words: "Security and UI/UX".
    public static func names(_ focuses: [PlanReviewFocus]) -> String {
        let titles = focuses.map(\.title)
        guard titles.count > 1 else { return titles.first ?? "" }
        return titles.dropLast().joined(separator: ", ") + " and " + titles.last!
    }
}

/// The critic's look at one plan, kept on the plan.
public struct PlanCritique: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case running, done, skipped }

    /// What accepting a finding does to the plan.
    public enum Change: String, Codable, Sendable, CaseIterable {
        /// A new step, placed after `after` ("0": first; none: last).
        case add
        /// Replaces step `step`'s title and detail with `newTitle` and `newDetail`.
        case edit
        /// Takes step `step` out of the plan.
        case remove
        /// Adds the detail to step `step`'s note for the agent, or to the plan's note.
        case note
    }

    public struct Finding: Codable, Hashable, Sendable {
        /// "important" or "minor".
        public var severity: String
        /// A short name for the change, as a person reads it in the list.
        public var title: String
        /// Why: what is missing or wrong, and why it matters. For a note, the text of the note.
        public var detail: String
        /// The step it changes, when it changes one.
        public var step: String?
        /// Set once the person accepted it or set it aside.
        public var used: Bool?
        /// The review it came from, a `PlanReviewFocus`.
        public var focus: String?
        /// A `Change`. Missing on an audit from 0.18: a note on its step, or a new step at the end.
        public var action: String?
        /// For add: the step the new one comes after. "0" puts it first.
        public var after: String?
        /// For add and edit: the step's title and detail as they will stand in the plan.
        public var newTitle: String?
        public var newDetail: String?

        public init(severity: String, title: String, detail: String, step: String? = nil, focus: PlanReviewFocus? = nil,
                    change: Change? = nil, after: String? = nil, newTitle: String? = nil, newDetail: String? = nil) {
            self.severity = severity
            self.title = title
            self.detail = detail
            self.step = step
            self.focus = focus?.rawValue
            self.action = change?.rawValue
            self.after = after
            self.newTitle = newTitle
            self.newDetail = newDetail
        }

        public var isImportant: Bool { severity.lowercased() == "important" }
        public var reviewFocus: PlanReviewFocus? { focus.flatMap(PlanReviewFocus.init(rawValue:)) }
        public var change: Change { action.flatMap(Change.init(rawValue:)) ?? (step == nil ? .add : .note) }
        /// The step's title once accepted: the proposed one, else the finding's.
        public var stepTitle: String { newTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title }
        public var stepDetail: String { newDetail.flatMap { $0.isEmpty ? nil : $0 } ?? detail }
    }

    public var status: Status
    /// The agent that critiques, by program name.
    public var critic: String
    /// The `ProductKind` it critiqued as.
    public var lens: String
    public var started: Date
    public var summary: String?
    public var findings: [Finding]?
    /// The reviews asked for, as `PlanReviewFocus` values. Missing on a critique from 0.18: UI/UX.
    public var focuses: [String]?

    public init(status: Status, critic: String, lens: ProductKind, started: Date = .now, focuses: [PlanReviewFocus] = [.experience]) {
        self.status = status
        self.critic = critic
        self.lens = lens.rawValue
        self.started = started
        self.focuses = focuses.map(\.rawValue)
    }

    public var kind: ProductKind { ProductKind(rawValue: lens) ?? .other }
    public var focusList: [PlanReviewFocus] {
        let list = (focuses ?? []).compactMap(PlanReviewFocus.init(rawValue:))
        return list.isEmpty ? [.experience] : list
    }
    public var open: [Finding] { (findings ?? []).filter { $0.used != true } }

    /// One line for the plan sheet.
    public var line: String {
        let name = AgentCatalog.name(critic)
        let reviews = PlanReviewFocus.names(focusList)
        switch status {
        case .running: return "\(name) is auditing the plan for \(reviews)"
        case .skipped: return summary ?? "Not audited"
        case .done:
            let all = findings ?? []
            let important = all.filter(\.isImportant).count
            if all.isEmpty { return "\(name) suggests no changes for \(reviews)" }
            return "\(name) suggests \(all.count) change\(all.count == 1 ? "" : "s") for \(reviews)" + (important > 0 ? ", \(important) important" : "")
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

    /// The auditor's first message. It reads the plan and the code, and writes one file of proposed edits; it changes
    /// nothing else. The person accepts each edit in ForgeDeck, which then makes the change to the plan.
    public static func prompt(_ plan: FeaturePlan, product: Product, kind: ProductKind, focuses: [PlanReviewFocus] = [.experience]) -> String {
        let folder = PlanWorkspace.path(plan)
        let focuses = focuses.isEmpty ? [.experience] : focuses
        let steps = plan.steps.filter { !$0.isSkipped }.map { step in
            "\(step.id). \(step.title)" + (step.isDone ? " (done: leave it alone)" : "")
                + (step.detail.map { "\n   " + String($0.prefix(400)).replacingOccurrences(of: "\n", with: " ") } ?? "")
        }.joined(separator: "\n")
        let reviews = focuses.map { focus in
            "\(focus.title) (focus \"\(focus.rawValue)\"), as \(focus.role(kind)). Check the plan against:\n"
                + focus.checklist(kind).map { "- " + $0 }.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let experienceOnly = Set(focuses).isSubset(of: [.experience, .gameplay])
        let scope = experienceOnly
            ? "Another agent already reviews the code of every task, so skip bugs, architecture, tests, and naming. Look only at what these audits cover."
            : "Look only at what these audits cover. Audit the plan, not code that is not written yet; read the existing code to know what the plan builds on."
        return """
        You are auditing ONE plan for \(product.name), a \(kind.title.lowercased()), before anyone builds it: \(PlanReviewFocus.names(focuses)).
        You propose edits to the plan. You do not make them: the person reads each one in \(Brand.name) and accepts it or sets it aside, \
        and \(Brand.name) changes the plan for the ones they accept. Change no code and no file other than the audit file below.

        ## Read first
        - The brief: `\(folder)/brief.md`, if it exists. It is what the person asked for; the plan must keep all of it.
        - The plan: `\(folder)/plan.json` (or `\(folder)/proposal.json`).
        - The code the plan touches, as much as you need to judge it.

        The plan \u{201C}\(plan.name)\u{201D}, in order (each step runs later as one agent session, with no one watching):
        \(steps)

        ## What to look for
        \(scope)

        \(reviews)

        ## How to propose an edit
        Each finding is one edit. Pick the smallest one that fixes the problem:
        - "edit": a step is close but misses something or gets it wrong. Give "step" and the step's full new "newTitle" and "newDetail" \
        (the whole detail as it should read, with acceptance criteria, not only what you add). Prefer this over adding a step.
        - "add": the plan needs work no step covers. Give "newTitle" and "newDetail" for the new step, and "after": the id of the step \
        it comes after, so it lands where it belongs in the order: after the steps it needs, before the steps that need it. \
        Use "0" to put it first. Leave "after" out only when it truly belongs at the end. Keep it to one session's work.
        - "remove": a step is out of scope for the brief, repeats another, or would hurt \(kind.audience) or the product. Give "step" and say why.
        - "note": guidance for the agent that runs a step, too small to change the step. Give "step" (or leave it out for the whole plan); \
        "detail" is the note.
        Never edit or remove a step marked done. Use only step ids from the list above. Do not reword a step that is fine.

        For every finding: "title" names the change in a few words ("Add a settings screen", "Step 3: also handle errors"). \
        "detail" says what is missing or wrong and why it matters (for a note, the note itself). "focus" is the audit it belongs to. \
        "severity" is "important" when leaving it out would clearly hurt \(kind.audience) or the product, otherwise "minor".
        At most \(maxFindings) findings, most important first. Fewer is fine, and none is right when the plan already covers it.

        ## Write the audit
        Write `\(path(plan))` as JSON, without Markdown fences:
        {"plan":"\(plan.id.uuidString)","summary":"One or two sentences: how ready the plan is, for these audits.","findings":[
         {"focus":"\(focuses[0].rawValue)","severity":"important","action":"add","after":"2","title":"Add …","detail":"Why it is needed","newTitle":"The new step's title","newDetail":"What it changes and how to check it is done"},
         {"focus":"\(focuses[0].rawValue)","severity":"minor","action":"edit","step":"3","title":"Step 3: also …","detail":"What step 3 misses","newTitle":"Step 3's title","newDetail":"Step 3's full new detail"},
         {"focus":"\(focuses[0].rawValue)","severity":"minor","action":"remove","step":"4","title":"Drop …","detail":"Why it does not belong"},
         {"focus":"\(focuses[0].rawValue)","severity":"minor","action":"note","step":"1","title":"…","detail":"The note for the agent running step 1"}]}
        Then tell the person, in one line: "The audit is ready: in \(Brand.name), open the plan (Review Plan in the banner at the top of the window, or the product's Work tab) and accept or dismiss each finding." and stop. Do not push, deploy, or touch GitHub issues.
        """
    }

    public enum Outcome: Hashable, Sendable {
        case none
        case critique(summary: String?, findings: [PlanCritique.Finding])
        case problem(String)
    }

    /// The critique file, checked like a review: a small regular file written since `since`, for this plan, with no secrets.
    public static func read(_ plan: FeaturePlan, folder: String, since: Date, focuses: [PlanReviewFocus] = PlanReviewFocus.allCases) -> Outcome {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: path(plan)),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let written = attrs[.modificationDate] as? Date, written >= since else { return .none }
        guard attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: url) else { return .problem("The audit file is not a small regular file.") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .problem("The audit file is not in the audit format.") }
        guard file.plan == plan.id else { return .problem("The audit file is for another plan.") }
        guard !Redactor.looksLikeSecret(String(decoding: data, as: UTF8.self)) else { return .problem("The audit file holds text that looks like a secret.") }
        let ids = Set(plan.steps.map(\.id))
        let open = Set(plan.steps.filter { !$0.isDone }.map(\.id))
        let clip = { (text: String?, limit: Int) -> String? in
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
        }
        let findings = file.findings.prefix(maxFindings).compactMap { finding -> PlanCritique.Finding? in
            guard let title = clip(finding.title, FeaturePlans.maxTitle) else { return nil }
            let severity = finding.severity.lowercased() == "important" ? "important" : "minor"
            // A focus that was not asked for, or none, goes to the first audit asked for.
            let focus = finding.reviewFocus.flatMap { focuses.contains($0) ? $0 : nil } ?? focuses.first
            let step = finding.step.flatMap { ids.contains($0) ? $0 : nil }
            var change = finding.change
            // An edit or removal must name a step that is still open. An edit of a step that isn't there is a new step;
            // a removal of one is nothing.
            if change == .edit, step.map(open.contains) != true { change = .add }
            if change == .remove, step.map(open.contains) != true { return nil }
            let after = change == .add ? finding.after.flatMap { $0 == "0" || ids.contains($0) ? $0 : nil } : nil
            let newTitle = change == .add || change == .edit
                ? clip(finding.newTitle, FeaturePlans.maxTitle).map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") } : nil
            let newDetail = change == .add || change == .edit ? clip(finding.newDetail, FeaturePlans.maxDetail) : nil
            if change == .edit, newTitle == nil, newDetail == nil { change = .note }
            return PlanCritique.Finding(severity: severity, title: title, detail: clip(finding.detail, FeaturePlans.maxDetail) ?? "",
                                        step: change == .add ? nil : step, focus: focus, change: change, after: after,
                                        newTitle: newTitle, newDetail: newDetail)
        }
        return .critique(summary: file.summary.map { String($0.prefix(FeaturePlans.maxSummary)) }, findings: findings)
    }

    /// The plan with an accepted finding's edit made. A note is not made here: it goes into the note sent with Approve.
    public static func apply(_ finding: PlanCritique.Finding, to plan: FeaturePlan) -> Result<FeaturePlan, FeaturePlans.EditProblem> {
        switch finding.change {
        case .note:
            return .success(plan)
        case .add:
            let first = finding.after == "0"
            switch FeaturePlans.addStep(to: plan, title: finding.stepTitle, detail: finding.stepDetail, after: first ? nil : finding.after) {
            case .failure(let problem): return .failure(problem)
            case .success(var edited):
                guard first, let added = edited.steps.firstIndex(where: { !plan.steps.map(\.id).contains($0.id) }) else { return .success(edited) }
                // First among the steps still to do: a step never goes before work already done.
                let firstOpen = edited.steps.firstIndex { !$0.isDone } ?? 0
                let step = edited.steps.remove(at: added)
                edited.steps.insert(step, at: min(firstOpen, edited.steps.endIndex))
                return .success(edited)
            }
        case .edit:
            guard let id = finding.step else { return .failure(.missing) }
            return FeaturePlans.editStep(id, title: finding.newTitle, detail: finding.newDetail, in: plan)
        case .remove:
            guard let id = finding.step else { return .failure(.missing) }
            return FeaturePlans.removeStep(id, from: plan)
        }
    }

    /// Where an accepted add puts the new step, in words.
    public static func placement(_ finding: PlanCritique.Finding, in plan: FeaturePlan) -> String {
        switch finding.after {
        case "0"?: return "first"
        case let id?: return plan.steps.contains { $0.id == id } ? "after step \(id)" : "at the end"
        case nil: return "at the end"
        }
    }

    /// A finding as a note on its step, or for the whole plan.
    public static func note(_ finding: PlanCritique.Finding, critic: String) -> String {
        "\(AgentCatalog.name(critic))'s \(finding.reviewFocus?.title ?? "plan") audit: \(finding.title). \(finding.detail)".trimmingCharacters(in: .whitespaces)
    }
}
