import Foundation

// Starter kits: a kickoff prompt and the skills to build it with, for a kind of project ForgeDeck knows well.
// Picking one fills the kickoff prompt from the person's idea and writes the kit's skills to .forgedeck/skills.json,
// so they wait on the Plans tab to be installed before the plan starts. Nothing installs until the person presses
// Install. The prompt stays editable: a kit is a starting point, not a contract.

public struct StarterKit: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var stack: [String]
    /// Programs the build will want. Shown as a hint; a missing one does not block the kit.
    public var tools: [String]
    /// The kickoff prompt. `{name}` and `{idea}` are replaced.
    public var prompt: String
    /// Written to `.forgedeck/skills.json`, where the Skills card offers them. Every entry passes `SkillSuggestions.check`.
    public var skills: [ProposedSkill]

    public static func find(_ id: String?) -> StarterKit? { all.first { $0.id == id } }

    /// The kickoff prompt for one project.
    public func kickoff(name: String, idea: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let idea = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.replacingOccurrences(of: "{name}", with: name.isEmpty ? "The project" : name)
            .replacingOccurrences(of: "{idea}", with: idea.isEmpty ? "(Not described yet. Ask me what it is before you plan.)" : idea)
    }

    /// The `.forgedeck/skills.json` the kit writes, in the format the agent's suggestions use.
    public var skillsFile: Data? {
        guard !skills.isEmpty else { return nil }
        struct File: Encodable { var skills: [ProposedSkill] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(File(skills: skills))
    }

    public var skillCount: String { "\(skills.count) skill\(skills.count == 1 ? "" : "s")" }

    // MARK: The kits

    public static let all: [StarterKit] = [macApp, roblox, webApp, wordpressPlugin]

    static let macApp = StarterKit(
        id: "mac-app", title: "Mac App",
        summary: "Native SwiftUI app with the bama skills, a self-test, and updates from GitHub releases",
        stack: ["Swift", "SwiftUI", "macOS"], tools: ["swift", "gh"],
        prompt: """
        # {name}: a native macOS app

        ## What it is
        {idea}

        ## How to build it
        Use the bama skills (Build any Mac app) for every step, in this order, and name the skill each task uses:
        1. `app-brief`: docs/BRIEF.md from the idea above. If something important is missing, ask me up to four questions.
        2. `user-stories`: docs/STORIES.md, a prioritized backlog with checkable acceptance criteria.
        3. `new-mac-app`: scaffold the app as a Swift package with SwiftUI, a build script that signs and installs \
        ~/Applications/{name}.app, a snapshot mode, an icon script, and git. No Xcode project.
        4. `mac-design`, `design-system`, and `app-icon`: the look and the real icon before the features.
        5. The stories in priority order with `swift-swiftui`, `os-integrations`, and `ux-design`. Each task ends with \
        `build-and-verify` (build with no warnings, look at the light and dark snapshots) and `test-mac-app` (Swift Testing \
        tests for the logic, and a self-test check for the story).
        6. `agent-cli` if the app holds data an agent should read or change.

        ## Updates from GitHub releases (required)
        The app updates itself the way ForgeDeck does: from the newest GitHub release of its own repository. No Sparkle, \
        no appcast, no server. The reference is ForgeDeck's code: \
        https://github.com/rmclain/forgedeck/blob/main/Sources/ForgeDeckKit/Services/Updater.swift, \
        https://github.com/rmclain/forgedeck/blob/main/Sources/ForgeDeck/AppModel+Update.swift, and \
        https://github.com/rmclain/forgedeck/blob/main/scripts/release.sh. Read them, then build the same design:
        - Info.plist names the update repository (owner/repo) in its own key. A build without it never checks.
        - Check once a day at most, on launch, and from a Check for Updates… menu item and a Settings › About row with \
        a "Check automatically" switch (on by default). Never check in snapshot, test, or self-test runs.
        - The check is one unauthenticated GET of `api.github.com/repos/<repo>/releases/latest`. Nothing about the Mac \
        or its data is sent. Ignore drafts and pre-releases. Compare dotted versions numerically ("0.10" is newer than "0.9").
        - The download is the release's `{name}*.zip` asset, over https, with redirects allowed only to github.com and \
        *.githubusercontent.com, and no credentials attached.
        - Unzip with `/usr/bin/ditto -x -k`. Install only when `codesign --verify --deep --strict` passes and the new \
        app's TeamIdentifier equals the running app's. An unsigned or ad hoc copy does not update itself; it says so.
        - Ask first: a sheet with the version, the release notes, and Install and Relaunch. Move the old app to the Trash, \
        move the new one into place (put the old one back if that fails), relaunch, and quit. User data is not touched.
        - `scripts/package.sh` builds, signs with the Developer ID Application identity and the hardened runtime, zips \
        with `ditto -c -k --keepParent`, and notarizes when a notarytool profile is set. `scripts/release.sh` checks that \
        the version was raised, runs package.sh, and publishes `v<version>` with the zip and notes from the commits since \
        the last release (`gh release create`).
        - Put the version logic, the release parsing, the trusted-host check, and the team parsing in testable code with tests.

        ## Done means
        The build has no warnings, the tests and the self-test pass, and you looked at the light and dark snapshots. \
        Commit after each working change with a message that says what I can now do.
        """,
        skills: [
            ProposedSkill(name: "bama", plugin: "bama", marketplace: "daveebbelaar/bama",
                          why: "Build any Mac app: brief, stories, the SwiftUI template, design, icon, build-and-verify, and tests", includes: ["skills"]),
            ProposedSkill(name: "swift-lsp", plugin: "swift-lsp", marketplace: SkillSuggestions.officialMarketplace,
                          why: "SourceKit-LSP, so the agent sees Swift errors and types as it edits", includes: ["lsp"]),
        ])

    static let roblox = StarterKit(
        id: "roblox-game", title: "Roblox Game",
        summary: "Luau game in Git with Rojo, built in vertical slices and playtested in Studio",
        stack: ["Roblox", "Luau", "Rojo"], tools: ["rojo", "selene"],
        prompt: """
        # {name}: a Roblox game

        ## What it is
        {idea}

        ## How the project works
        - Code lives in this Git repository, not only in the cloud place. A Rojo project (`default.project.json`) maps \
        `src/` into the place and is the source of truth: a Studio edit to a script Rojo maps is overwritten on the next \
        sync, so change code here. Use Aftman or Rokit to pin the tools (Rojo, selene, StyLua, luau-lsp), and Wally for packages.
        - Layout: authoritative game logic in ServerScriptService (`src/server`), shared modules and remotes in \
        ReplicatedStorage (`src/shared`), client code and UI in StarterPlayerScripts and StarterGui (`src/client`). \
        Modules have an Init/Start lifecycle. Typed Luau (`--!strict`) everywhere.
        - Treat every remote payload as untrusted: check its types and ranges on the server, and rate-limit it. The \
        server decides damage, currency, and inventory; the client only asks.
        - Data goes through one DataStore module with session locking, retries, and a schema version.
        - Design for phones first: touch controls, safe areas, UI that scales, and a gamepad path.
        - No third-party Creator Store asset or model goes in without a security check for hidden scripts.
        - If the Roblox Studio MCP server is connected, use it to start and stop playtests and read the console. If it \
        is not, say what to playtest and wait for me.

        ## How to build it
        Use the Roblox skills (from AshExplained/roblox-skills and gamedev-skills/awesome-gamedev-agent-skills) and name \
        the skill each task uses:
        1. `roblox-game-development-lifecycle`: shape the idea into a core loop, the first session, and what makes \
        players come back. If something important is missing, ask me up to four questions.
        2. Plan in vertical slices: the first slice is the smallest version of the core loop a player can try. Later \
        slices add progression, saving, UI polish, then monetization.
        3. Set up the Rojo project, selene, StyLua, and luau-lsp first, so every task can be checked.
        4. Build each slice with `roblox-luau-architecture` and `roblox-luau` for code, `roblox-ui` and `roblox-game-ux` \
        for screens, and `roblox-datastore-persistence` for saving. Check remotes and the economy with `roblox-security-economy`.
        5. End each slice with `roblox-playtest-qa`: a playtest on desktop and a phone-sized view, with the console clean.

        ## Done means
        `selene src` and `stylua --check src` pass, `rojo build -o build.rbxlx` succeeds, luau-lsp reports no errors, \
        and the slice works in a playtest. Commit after each working slice with a message that says what a player can now do. \
        Never publish the place or change its live settings; I do that in Studio.
        """,
        skills: [
            ProposedSkill(name: "roblox-game-development-lifecycle", repo: "AshExplained/roblox-skills",
                          why: "Routes each step of a Roblox game, from the idea and core loop to slices and release"),
            ProposedSkill(name: "roblox-luau-architecture", repo: "AshExplained/roblox-skills",
                          why: "Server and client split, module lifecycle, and safe remotes"),
            ProposedSkill(name: "roblox-luau", repo: "gamedev-skills/awesome-gamedev-agent-skills",
                          why: "Luau and the Roblox services: script types, the task library, typed Luau, and checks with selene and luau-lsp"),
            ProposedSkill(name: "roblox-ui", repo: "gamedev-skills/awesome-gamedev-agent-skills",
                          why: "ScreenGui, scaling layouts, safe areas, touch and gamepad UI"),
            ProposedSkill(name: "roblox-game-ux", repo: "AshExplained/roblox-skills",
                          why: "Onboarding, feedback, and mobile-first game UX"),
            ProposedSkill(name: "roblox-datastore-persistence", repo: "AshExplained/roblox-skills",
                          why: "Saving player data safely with DataStores"),
            ProposedSkill(name: "roblox-security-economy", repo: "AshExplained/roblox-skills",
                          why: "Server authority, remote validation, and an exploit-resistant economy"),
            ProposedSkill(name: "roblox-playtest-qa", repo: "AshExplained/roblox-skills",
                          why: "Playtest checklists for each slice, on desktop and phone"),
        ])

    static let webApp = StarterKit(
        id: "web-app", title: "Web App",
        summary: "Next.js and TypeScript, designed with care, tested in a browser, ready for Vercel",
        stack: ["Next.js", "React", "TypeScript"], tools: ["node", "npx"],
        prompt: """
        # {name}: a web app

        ## What it is
        {idea}

        ## How to build it
        - Next.js with the App Router and TypeScript in strict mode, created with `create-next-app`. Server components \
        by default; client components only where there is interaction.
        - Use the `frontend-design` skill for every screen: a clear visual direction, real typography and spacing, light \
        and dark, and states for loading, empty, and errors. No placeholder lorem ipsum in a finished task.
        - Keep secrets in environment variables and list their names in `.env.example`. Validate every request body on \
        the server.
        - Tests: unit tests for logic, and a Playwright check of each main flow in a real browser.
        - Deployment is planned for Vercel, using the Vercel skills. Do not deploy, link a project, or add environment \
        variables to Vercel; describe what I need to do and I do it.

        ## Plan
        Start with the smallest version of the main flow a person can use end to end, then add to it. If something \
        important is missing, ask me up to four questions first.

        ## Done means
        `npm run build` and `npm run lint` pass, the tests pass, and you looked at each changed page. Commit after each \
        working change with a message that says what I can now do.
        """,
        skills: [
            ProposedSkill(name: "frontend-design", plugin: "frontend-design", marketplace: SkillSuggestions.officialMarketplace,
                          why: "Distinctive, production-grade interfaces instead of generic layouts", includes: ["skills"]),
            ProposedSkill(name: "vercel", plugin: "vercel", marketplace: SkillSuggestions.officialMarketplace,
                          why: "Next.js on Vercel: functions, caching, environment variables, deployments", includes: ["skills", "hooks", "mcp"]),
            ProposedSkill(name: "playwright", plugin: "playwright", marketplace: SkillSuggestions.officialMarketplace,
                          why: "Drives a real browser to check each flow", includes: ["mcp"]),
            ProposedSkill(name: "typescript-lsp", plugin: "typescript-lsp", marketplace: SkillSuggestions.officialMarketplace,
                          why: "TypeScript errors and types as the agent edits", includes: ["lsp"]),
        ])

    static let wordpressPlugin = StarterKit(
        id: "wordpress-plugin", title: "WordPress Plugin",
        summary: "A secure, tested plugin with PHPStan, run locally in WordPress Playground",
        stack: ["WordPress", "PHP"], tools: ["php", "composer"],
        prompt: """
        # {name}: a WordPress plugin

        ## What it is
        {idea}

        ## How to build it
        - A plugin folder with its main file and header, a namespace and an autoloader through Composer, and no code \
        that runs when the file is loaded directly. Requires PHP 8.1 and a current WordPress.
        - Use `wp-plugin-development` for structure, hooks, settings, and activation; `wp-security-review` for every \
        input and output (nonces, capability checks, sanitizing in, escaping out, prepared queries).
        - Run it locally with WordPress Playground (`wp-playground-development`), with a blueprint that installs the plugin.
        - Tests and checks with `wp-test-strategy` and `wp-phpstan-review`: PHPUnit for the logic, PHPStan with the \
        WordPress extension, and WordPress coding standards.
        - Text goes through translation functions with the plugin's text domain.

        ## Plan
        Start with the smallest version that does the main job in the admin and on the site, then add to it. If \
        something important is missing, ask me up to four questions first.

        ## Done means
        PHPStan and the coding standards pass, the tests pass, and the plugin activates and works in Playground with \
        no notices. Commit after each working change with a message that says what I can now do. Never push to a live site.
        """,
        skills: [
            ProposedSkill(name: "wp-plugin-development", repo: "jorgerosal/wordpress-skills",
                          why: "Plugin structure, hooks, settings, activation, and releases"),
            ProposedSkill(name: "wp-security-review", repo: "jorgerosal/wordpress-skills",
                          why: "Nonces, capabilities, sanitizing, escaping, and safe queries"),
            ProposedSkill(name: "wp-playground-development", repo: "jorgerosal/wordpress-skills",
                          why: "Runs the plugin locally in WordPress Playground"),
            ProposedSkill(name: "wp-test-strategy", repo: "jorgerosal/wordpress-skills",
                          why: "PHPUnit and integration tests for the plugin"),
            ProposedSkill(name: "wp-phpstan-review", repo: "jorgerosal/wordpress-skills",
                          why: "Static analysis with PHPStan and the WordPress stubs"),
            ProposedSkill(name: "php-lsp", plugin: "php-lsp", marketplace: SkillSuggestions.officialMarketplace,
                          why: "PHP errors and types as the agent edits", includes: ["lsp"]),
        ])
}
