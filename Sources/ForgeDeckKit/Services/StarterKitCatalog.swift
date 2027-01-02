import Foundation

// The starter kits. Every skill name, plugin name, and repository here was read from its repository or marketplace,
// not guessed; StarterKitsTests checks each entry the way the Skills card does. Versions and conventions as of
// December 2026. Reviewed against: bama, TabooHarmony/roblox-brain (v3.0.1), AshExplained/roblox-skills, Roblox/roblox-studio-agent-plugin,
// WordPress/agent-skills, expo/skills, callstackincubator/agent-skills, anthropics/skills, phaserjs/phaser,
// Unity-Technologies/skills, pbakaus/impeccable, Leonxlnx/taste-skill, Nutlope/hallmark, gamedev-skills/awesome-gamedev-agent-skills,
// CloudAI-X/threejs-skills, htdt/godogen, yomotsu/camera-controls, mxgmn/WaveFunctionCollapse, tomlooman/ActionRoguelike,
// anomalyco/blood (v0.0.26, skills/blood/SKILL.md).

extension StarterKit {
    public static let all: [StarterKit] = [macApp, mobileApp, webApp, saas, wordpressPlugin, aiAgent, mcpServer, blood, roblox, unity, unreal, godot, phaser, threeJS, gameAnything]

    // MARK: Shared pieces

    static let official = SkillSuggestions.officialMarketplace

    /// The three ways to design a website, for the web kits.
    static let webDesigns: [Design] = [
        Design(id: "impeccable", title: "Impeccable",
               summary: "A design vocabulary and review loop: shape, critique, audit, polish. Catches generic AI-made patterns.",
               skill: ProposedSkill(name: "impeccable", repo: "pbakaus/impeccable",
                                    why: "Design direction, critique, audit, and polish for every screen, with a DESIGN.md design system"),
               guidance: """
               Use the `impeccable` skill for the interface. Before the first screen, shape the direction and write \
               DESIGN.md (type, color, spacing, motion). After each screen, run its critique and audit and fix what they \
               find before the task is done. Avoid the generic patterns it flags.
               """),
        Design(id: "taste", title: "Taste Skill",
               summary: "Art direction for marketing sites at the level of the best product companies: real imagery, one idea per screen.",
               skill: ProposedSkill(name: "taste-skill", plugin: "taste-skill", marketplace: "Leonxlnx/taste-skill",
                                    why: "Art direction for the site: real imagery and product UI, one idea per section, a real-browser finish check",
                                    includes: ["skills"]),
               guidance: """
               Use the Taste Skill (`design-taste-frontend`) for the interface. Art-direct it like a top product company's \
               site: real photography and real product UI instead of placeholders, one idea per section, and its \
               real-browser finish check before a page is done.
               """),
        Design(id: "hallmark", title: "Hallmark",
               summary: "Builds each page around what the visitor came to do, from material themes, then lints it in a real browser.",
               skill: ProposedSkill(name: "hallmark", repo: "Nutlope/hallmark",
                                    why: "Pages built around the visitor's goal from material themes, checked in a real browser and by a fresh reviewer"),
               guidance: """
               Use the `hallmark` skill for the interface. For each new page, let it pick a material theme and build \
               around what the visitor came to do, then run its audit in a real browser and its fresh-context review \
               before the page is done.
               """),
    ]

    static let playwright = ProposedSkill(name: "playwright", plugin: "playwright", marketplace: official,
                                          why: "Drives a real browser to check each flow", includes: ["mcp"])
    static let typescriptLSP = ProposedSkill(name: "typescript-lsp", plugin: "typescript-lsp", marketplace: official,
                                             why: "TypeScript errors and types as the agent edits", includes: ["lsp"])
    static let vercel = ProposedSkill(name: "vercel", plugin: "vercel", marketplace: official,
                                      why: "Next.js on Vercel: functions, caching, environment variables, deployments", includes: ["skills", "hooks", "mcp"])
    static let shadcn = ProposedSkill(name: "shadcn", repo: "shadcn-ui/ui", why: "shadcn/ui components and its CLI")
    static let reactBestPractices = ProposedSkill(name: "react-best-practices", repo: "vercel-labs/agent-skills",
                                                  why: "Vercel's React and Next.js performance rules")
    static let mcpBuilder = ProposedSkill(name: "mcp-builder", repo: "anthropics/skills",
                                          why: "How to design, build, and evaluate an MCP server's tools")

    static let doneLine = "Commit after each working change with a message that says what I can now do."

    // MARK: Apps

    static let macApp = StarterKit(
        id: "mac-app", title: "Mac App", summary: "Native SwiftUI app with the bama skills, a self-test, and updates from GitHub releases",
        category: .apps, stack: ["Swift", "SwiftUI", "macOS"], tools: ["swift", "gh"],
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
        tests for the logic, and a self-test check for the story, run with that story's self-test area only).
        6. `agent-cli` if the app holds data an agent should read or change.

        ## Self-test: areas while working, everything once per release (required)
        The full self-test opens the app and takes over the screen, so it belongs to the release, not to each task. This \
        overrides the bama skills and the template's CLAUDE.md where they run all of it after every change.
        - Group the checks in `SelfTest.swift` into named areas. `tools/selftest.sh <area> [<area>…]` runs only those; with \
        no area it runs everything. An unknown area fails and lists the areas.
        - A task runs the areas it touched, and that is enough for its acceptance criteria. Never write "the full self-test \
        passes" into a task, except the one that verifies a release.
        - `scripts/release.sh` runs the full self-test and publishes nothing unless it passes.
        - Write these rules and the list of areas into CLAUDE.md when you scaffold the app, so every later session follows them.

        ## Updates from GitHub releases (required)
        The app updates itself the way ForgeDeck does: from the newest GitHub release of its own repository. No Sparkle, \
        no appcast, no server. Read ForgeDeck's code first: \
        https://github.com/rmclain/forgedeck/blob/main/Sources/ForgeDeckKit/Services/Updater.swift, \
        https://github.com/rmclain/forgedeck/blob/main/Sources/ForgeDeck/AppModel+Update.swift, and \
        https://github.com/rmclain/forgedeck/blob/main/scripts/release.sh. Then build the same design:
        - Info.plist names the update repository (owner/repo) in its own key. A build without it never checks.
        - Check once a day at most, on launch, and from a Check for Updates… menu item and a Settings › About row with \
        a "Check automatically" switch (on by default). Never check in snapshot, test, or self-test runs.
        - The check is one unauthenticated GET of `api.github.com/repos/<repo>/releases/latest`. Nothing about the Mac \
        or its data is sent. Ignore drafts and pre-releases. Compare dotted versions numerically ("0.10" is newer than "0.9").
        - The download is the release's zip asset, over https, with redirects allowed only to github.com and \
        *.githubusercontent.com, and no credentials attached.
        - Unzip with `/usr/bin/ditto -x -k`. Install only when `codesign --verify --deep --strict` passes and the new \
        app's TeamIdentifier equals the running app's. An unsigned or ad hoc copy does not update itself; it says so.
        - Ask first: a sheet with the version, the release notes, and Install and Relaunch. Move the old app to the Trash, \
        move the new one into place (put the old one back if that fails), relaunch, and quit. User data is not touched.
        - `scripts/package.sh` builds, signs with the Developer ID Application identity and the hardened runtime, zips \
        with `ditto -c -k --keepParent`, and notarizes when a notarytool profile is set. `scripts/release.sh` checks that \
        the version was raised, runs the full self-test, runs package.sh, and publishes `v<version>` with the zip and notes from the commits since \
        the last release (`gh release create`).
        - Put the version logic, the release parsing, the trusted-host check, and the team parsing in testable code with tests.

        {references}

        ## Done means
        The build has no warnings, the tests and the self-test areas you touched pass, and you looked at the light and dark snapshots. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "bama", plugin: "bama", marketplace: "daveebbelaar/bama",
                          why: "Build any Mac app: brief, stories, the SwiftUI template, design, icon, build-and-verify, and tests", includes: ["skills"]),
            ProposedSkill(name: "swift-lsp", plugin: "swift-lsp", marketplace: official,
                          why: "SourceKit-LSP, so the agent sees Swift errors and types as it edits", includes: ["lsp"]),
        ],
        references: [
            Reference("mrkai77/Loop", "A SwiftUI Mac app with its own updater from GitHub releases (Loop/Updater), no Sparkle"),
            Reference("exelban/stats", "A menu bar app that updates from GitHub releases/latest (Kit/plugins/Updater.swift)"),
            Reference("CodeEditApp/CodeEdit", "A large SwiftUI and AppKit codebase, for structure as the app grows"),
        ])

    static let mobileApp = StarterKit(
        id: "mobile-app", title: "Mobile App", summary: "iOS and Android from one codebase with Expo, Expo Router, and EAS builds",
        category: .apps, stack: ["Expo", "React Native", "TypeScript"], tools: ["node", "npx"],
        prompt: """
        # {name}: a mobile app for iOS and Android

        ## What it is
        {idea}

        ## How to build it
        - Expo (SDK 58 or newer) with Expo Router and TypeScript, created with `npx create-expo-app@latest`. Use the \
        Expo skills for structure, navigation, native UI, data fetching, and EAS. Add native packages with \
        `npx expo install` so versions match the SDK, and develop in a development build, not Expo Go.
        - Follow the React Native best practices skills: lists that stay smooth, no work on the JS thread during \
        animations, images sized for the screen. Respect safe areas, dynamic type, dark mode, and VoiceOver and TalkBack labels.
        - Keep secrets out of the app bundle: anything secret lives on a server. Public config goes in `app.config.ts`.
        - Tests: Jest with `jest-expo` and React Native Testing Library for logic and screens.
        - Builds and store releases go through EAS. Do not submit to a store, create an EAS project, or change store \
        listings; tell me what to do and I do it.

        ## Plan
        Start with the smallest version of the main flow a person can use on a phone, then add to it. If something \
        important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npx expo install --check`, `npx expo-doctor`, `npx tsc --noEmit`, `npx expo lint`, and `npx jest --ci` pass, \
        `npx expo export --platform all` succeeds, and you looked at each changed screen on the iOS simulator and an \
        Android emulator. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "expo", plugin: "expo", marketplace: official,
                          why: "Expo's own skills: project structure, Expo Router, native UI, data fetching, dev builds, EAS", includes: ["skills", "mcp"]),
            ProposedSkill(name: "building-react-native-apps", plugin: "building-react-native-apps", marketplace: "callstackincubator/agent-skills",
                          why: "Callstack's React Native performance, navigation, and upgrade skills", includes: ["skills"]),
            ProposedSkill(name: "testing-react-native-apps", plugin: "testing-react-native-apps", marketplace: "callstackincubator/agent-skills",
                          why: "React Native Testing Library, driving a device, and CI", includes: ["skills"]),
            ProposedSkill(name: "react-native-skills", repo: "vercel-labs/agent-skills", why: "React Native performance rules"),
            ProposedSkill(name: "app-store-screenshots", repo: "ParthJadhav/app-store-screenshots",
                          why: "Marketing screenshots for the App Store and Google Play"),
        ],
        references: [
            Reference("bluesky-social/social-app", "A large production Expo app on iOS, Android, and web"),
            Reference("infinitered/ignite", "A proven project structure, generators, and test setup for React Native"),
            Reference("obytes/react-native-template-obytes", "Expo with pnpm, NativeWind, environment handling, and CI"),
            Reference("expo/examples", "One small example per integration"),
        ])

    // MARK: Web

    static let webApp = StarterKit(
        id: "web-app", title: "Web App", summary: "Next.js and TypeScript with your choice of design skill, tested in a real browser",
        category: .web, stack: ["Next.js", "React", "TypeScript"], tools: ["node", "npx"],
        prompt: """
        # {name}: a web app

        ## What it is
        {idea}

        ## How to build it
        - Next.js 16 with the App Router and TypeScript in strict mode, created with `create-next-app`. Server \
        components by default; client components only where there is interaction. Tailwind and shadcn/ui for components.
        - Every screen has light and dark, and states for loading, empty, and errors. No placeholder text in a finished task.
        - Keep secrets in environment variables and list their names in `.env.example`. Validate every request body on \
        the server.
        - Tests: unit tests for logic, and a Playwright check of each main flow in a real browser.
        - Deployment is planned for Vercel. Do not deploy, link a project, or add environment variables to Vercel; \
        describe what I need to do and I do it.

        {design}

        ## Plan
        Start with the smallest version of the main flow a person can use end to end, then add to it. If something \
        important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npm run build`, `npm run lint`, and the tests pass, and you looked at each changed page in light and dark at a \
        phone and a desktop width. \(doneLine)
        """,
        skills: [shadcn, reactBestPractices, vercel, playwright, typescriptLSP],
        references: [
            Reference("vercel/next.js", "The examples folder: the official pattern for nearly every integration"),
            Reference("shadcn-ui/ui", "How components, theming, and the registry fit together"),
            Reference("vercel/chatbot", "A current, production-grade Next.js 16 app from Vercel"),
        ],
        designs: webDesigns)

    static let saas = StarterKit(
        id: "saas", title: "SaaS", summary: "Accounts, teams, and subscriptions with Next.js, Supabase, and Stripe",
        category: .web, stack: ["Next.js", "Supabase", "Stripe", "TypeScript"], tools: ["node", "supabase", "stripe"],
        prompt: """
        # {name}: a SaaS product

        ## What it is
        {idea}

        ## How to build it
        - Next.js 16 with the App Router and TypeScript in strict mode, Tailwind and shadcn/ui for components.
        - Supabase for Postgres and auth, with `@supabase/ssr` for sessions. Every table has row level security, and \
        every policy has a pgTAP test. Schema changes are migrations in `supabase/migrations`, run against a local \
        Supabase (`supabase start`).
        - Stripe for billing: Checkout Sessions to subscribe, the Customer Portal to change or cancel, and a webhook \
        that verifies the signature and is safe to receive twice. The database follows the webhook, never the redirect.
        - Plans and prices live in one config file. Feature access is checked on the server from the subscription.
        - Keep secrets in environment variables and list their names in `.env.example`. Use Stripe test mode and a local \
        Supabase only. Do not create live products, deploy, or touch a hosted Supabase project; tell me what to do.

        {design}

        ## Plan
        Build in this order, each one usable before the next: sign up and sign in; the app's core feature for one \
        account; plans, checkout, and the webhook; the customer portal and plan limits; teams and invitations if the \
        idea needs them; the marketing site. If something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npm run lint`, `npx tsc --noEmit`, the unit tests, and `next build` pass; `supabase db reset`, `supabase db lint`, \
        and `supabase test db` pass; `stripe trigger checkout.session.completed` and \
        `stripe trigger customer.subscription.updated` update the database through `stripe listen`; and the Playwright \
        tests of sign-up and checkout pass. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "stripe", plugin: "stripe", marketplace: official,
                          why: "Stripe's best practices, docs, and integration planner, with Stripe's MCP server", includes: ["skills", "mcp"]),
            ProposedSkill(name: "supabase", repo: "supabase/agent-skills", why: "Supabase auth, storage, and the CLI"),
            ProposedSkill(name: "supabase-postgres-best-practices", repo: "supabase/agent-skills",
                          why: "Schema, migrations, indexes, and row level security policies with their tests"),
            shadcn, vercel, playwright,
        ],
        references: [
            Reference("mickasmt/next-saas-stripe-starter", "A current Next.js 16 SaaS starter with Stripe subscriptions, roles, and organizations"),
            Reference("nextjs/saas-starter", "A clean model of Stripe Checkout, the Customer Portal, and the webhook"),
            Reference("vercel/next.js", "examples/with-supabase: the official @supabase/ssr auth pattern"),
        ],
        designs: webDesigns)

    static let wordpressPlugin = StarterKit(
        id: "wordpress-plugin", title: "WordPress Plugin", summary: "A secure, tested plugin with WordPress's own agent skills and Plugin Check",
        category: .web, stack: ["WordPress", "PHP"], tools: ["php", "composer"],
        prompt: """
        # {name}: a WordPress plugin

        ## What it is
        {idea}

        ## How to build it
        - A plugin folder with its main file and header, a namespace and an autoloader through Composer, and no code \
        that runs when the file is loaded directly. Requires PHP 8.1 and a current WordPress.
        - Use WordPress's own skills: `wp-plugin-development` for structure, hooks, settings, and activation; \
        `wp-plugin-directory-guidelines` so it can be published on WordPress.org; `wp-env` or `wp-playground` to run it \
        locally; `wp-phpstan` for static analysis.
        - Security in every task: nonces, capability checks, sanitize input, escape output, and prepared queries \
        (`wp-security-review`).
        - Text goes through translation functions with the plugin's text domain.

        ## Plan
        Start with the smallest version that does the main job in the admin and on the site, then add to it. If \
        something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        PHPStan, the WordPress coding standards, and the PHPUnit tests pass, `wp plugin check` reports no errors, and the \
        plugin activates and works locally with no notices. \(doneLine) Never push to a live site.
        """,
        skills: [
            ProposedSkill(name: "wp-plugin-development", repo: "WordPress/agent-skills",
                          why: "WordPress's own skill for plugin structure, hooks, settings, activation, and releases"),
            ProposedSkill(name: "wp-plugin-directory-guidelines", repo: "WordPress/agent-skills",
                          why: "What WordPress.org requires before a plugin can be listed"),
            ProposedSkill(name: "wp-env", repo: "WordPress/agent-skills", why: "A local WordPress in Docker for development and tests"),
            ProposedSkill(name: "wp-playground", repo: "WordPress/agent-skills", why: "Runs the plugin in WordPress Playground with a blueprint"),
            ProposedSkill(name: "wp-phpstan", repo: "WordPress/agent-skills", why: "Static analysis with PHPStan and the WordPress stubs"),
            ProposedSkill(name: "wp-security-review", repo: "jorgerosal/wordpress-skills",
                          why: "Nonces, capabilities, sanitizing, escaping, and safe queries"),
            ProposedSkill(name: "php-lsp", plugin: "php-lsp", marketplace: official, why: "PHP errors and types as the agent edits", includes: ["lsp"]),
        ],
        references: [
            Reference("WordPress/plugin-check", "The checks WordPress.org runs on a plugin; also the done check"),
            Reference("10up/wp-scaffold", "A maintained, modern plugin and theme structure from 10up"),
            Reference("WordPress/block-development-examples", "Official examples for blocks, if the plugin adds any"),
            Reference("WordPress/blueprints", "Playground blueprints to run the plugin with demo content"),
        ])

    // MARK: AI

    static let aiAgent = StarterKit(
        id: "ai-agent", title: "AI Agent", summary: "An agent or AI feature built on Claude with the Agent SDK, tools, and evals",
        category: .ai, stack: ["TypeScript", "Claude Agent SDK"], tools: ["node", "npx"],
        prompt: """
        # {name}: an AI agent

        ## What it is
        {idea}

        ## How to build it
        - TypeScript with the Claude Agent SDK (`@anthropic-ai/claude-agent-sdk`) for an agent that uses tools, or the \
        Claude API SDK (`@anthropic-ai/sdk`) for a single call. Use the `claude-api` skill for current model names, \
        prompt caching, streaming, and tool use; never pick a model from memory. Pin exact SDK versions: they change often.
        - Tools are small, typed, and safe to retry. Anything that writes, spends money, or sends a message asks first.
        - The API key comes from an environment variable and is listed in `.env.example`. Log token use per run.
        - Tests mock the client for logic. A small eval script with real cases runs against the live API and reports a \
        pass rate, so changes to prompts can be compared.

        ## Plan
        Start with the smallest version that does the main job end to end on one real example, then add tools, \
        evals, and an interface. If something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npx tsc --noEmit` and the tests pass, the `agent-sdk-verifier-ts` agent finds no problems, and the eval script \
        runs. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "claude-api", repo: "anthropics/skills",
                          why: "Current Claude models, the SDKs, tool use, caching, streaming, and the Agent SDK"),
            ProposedSkill(name: "agent-sdk-dev", plugin: "agent-sdk-dev", marketplace: official,
                          why: "Anthropic's /new-sdk-app command and the Agent SDK verifier agents", includes: ["commands", "agents"]),
            mcpBuilder, typescriptLSP,
        ],
        references: [
            Reference("anthropics/claude-agent-sdk-demos", "Small, complete Agent SDK apps: email, research, and chat agents"),
            Reference("anthropics/claude-quickstarts", "Anthropic's starting points for Claude apps"),
            Reference("vercel/chatbot", "A production chat interface with the AI SDK, if the agent needs a web front end"),
        ])

    static let mcpServer = StarterKit(
        id: "mcp-server", title: "MCP Server", summary: "Give agents a new tool: a TypeScript MCP server tested with the Inspector",
        category: .ai, stack: ["TypeScript", "MCP"], tools: ["node", "npx"],
        prompt: """
        # {name}: an MCP server

        ## What it is
        {idea}

        ## How to build it
        - TypeScript with the MCP TypeScript SDK v2 (`@modelcontextprotocol/server`, and `@modelcontextprotocol/node` \
        for Streamable HTTP), Zod 4 for schemas, and the current spec (2026-07-28). Do not start from the v1 \
        `@modelcontextprotocol/sdk` package.
        - Design the tools first with the `mcp-builder` skill: few tools with clear names and descriptions, inputs the \
        model can fill in, outputs it can use, and errors that say how to recover. Read-only tools are marked so.
        - Transports: stdio for local use, and Streamable HTTP if the idea needs a remote server. Secrets come from \
        environment variables, never from tool arguments.
        - Tests: Vitest for each tool's logic, and an in-memory client test that lists and calls the tools.

        ## Plan
        Start with one tool that does the main job end to end, tested with the Inspector, then add the rest. If \
        something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npm run build`, `npx tsc --noEmit`, and `npx vitest run` pass, and `npx @modelcontextprotocol/inspector --cli \
        node build/index.js --method tools/list` lists the tools and a `tools/call` of each one works. Then tell me the \
        `claude mcp add` command to try it. \(doneLine)
        """,
        skills: [
            mcpBuilder,
            ProposedSkill(name: "mcp-server-dev", plugin: "mcp-server-dev", marketplace: official,
                          why: "Anthropic's skills for building MCP servers, MCP Apps, and MCPB bundles", includes: ["skills"]),
            ProposedSkill(name: "mcp-typescript-sdk-skills", repo: "modelcontextprotocol/typescript-sdk",
                          why: "The TypeScript SDK's own guide to its v2 packages"),
            typescriptLSP,
        ],
        references: [
            Reference("modelcontextprotocol/servers", "The reference servers, including everything and filesystem"),
            Reference("modelcontextprotocol/typescript-sdk", "examples/: the v2 server patterns, stdio and Streamable HTTP"),
            Reference("github/github-mcp-server", "Toolsets, a read-only mode, and tool naming in a widely used server"),
            Reference("cloudflare/mcp-server-cloudflare", "Remote MCP servers with OAuth"),
        ])

    // MARK: Languages

    /// Blood (blood-lang.org): pre-alpha, so its own skill, not memory, decides the syntax.
    static let blood = StarterKit(
        id: "blood-app", title: "Blood", summary: "A fast native or WebAssembly program in the Blood language, tested with swapped-in services",
        category: .apps, stack: ["Blood", "native code", "WebAssembly"], tools: ["blood", "clang"],
        prompt: """
        # {name}: a program in Blood

        ## What it is
        {idea}

        ## Blood
        Blood (https://blood-lang.org) is a general-purpose language that compiles to native code and WebAssembly, \
        checks ownership at compile time without a garbage collector, and makes functions name the services they use \
        (`needs { std.sys.Fs }`), so tests can swap them. It is early pre-alpha (v0.0.26 in December 2026) with no \
        backward compatibility before 1.0, so what you remember about it is probably out of date.

        ## Set up
        1. Check `blood --version` (it installs to `~/.blood/bin`). Blood on macOS needs macOS 15 or later on Apple \
        Silicon and the Xcode Command Line Tools (`xcode-select -p`). On another Mac, stop and tell me.
        2. If it is missing, ask me before you run its installer: `curl -fsSL https://blood-lang.org/install.sh | sh`, \
        then put `~/.blood/bin` on PATH. `blood update` moves to a newer release; a project pins its compiler version.
        3. Load the `blood` skill before writing any Blood, and follow its "Write this" table over anything you remember. \
        Blood looks like Rust and is not: no `let mut`, `needs` and `fails` go after the return type, `.Some(x)` and \
        `.Err(e)`, closures are `{ x => ... }`, no trailing semicolons. `blood guide`, `blood guide std`, and \
        `blood guide packages|effects|ffi` print the current rules. Note in `CLAUDE.md` and `AGENTS.md` that every \
        Blood task loads the `blood` skill first.

        ## How to build it
        - Make this folder the package root (`package.blood`): run `blood new` for a package named after the project, \
        in a temporary folder if it will not write into this one, and move its files here.
        - Before writing any helper, even a small one, look for it: `blood pkg search <keyword>` and \
        `blood map --sig 'std.*<keyword>*'`. Preview a package with `blood pkg add <name> --dry-run` before adding it. \
        HTTP, SQL, JSON, CLI parsing (`@derive(cli.Command)`), logging, and native UI (`ui`) already exist.
        - Every function that touches the file system, clock, network, or processes says so with `needs`, and its \
        failures with `fails`. Tests swap those services with `provide { std.sys.MemFs }`, `std.sys.Clock.Fixed`, or \
        `std.tasks.Tasks.Deterministic`, so they never touch the real disk or wait on real time.
        - Tests are `test "name" { ... }` blocks with `assert`. Write a property test \
        (`test "name" (seed: u64, mut random: std.Tape)`) for anything with a rule that must always hold, and keep the \
        printed `--replay` command of any failure as a regular test.
        - A window or app uses the `ui` package (native on macOS and Linux, and in the browser). A WebAssembly build \
        uses `--target` (see the repository's docs/targets.md) and needs `wasm-ld`.
        - Pre-alpha limits: Blood's cryptography and TLS are unaudited. If the idea needs either for real users \
        (passwords, payments, a public HTTPS server), tell me before you plan and suggest how to keep that part out of Blood.

        ## Plan
        Start with the smallest version that does the main job end to end on one real input, with its tests, then \
        grow it. If something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `blood test`, `blood check`, and `blood lint` pass, and `blood build` makes a program that runs on a real \
        input. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "blood", repo: "anomalyco/blood",
                          why: "Blood's own rules: current syntax, the std signatures, packages that already exist, and the test and check loop"),
        ],
        references: [
            Reference("anomalyco/blood", "examples/ and pkg/ui/examples/: how real Blood projects are laid out and tested"),
            Reference("anomalyco/blood-benchmarks", "The same programs in Blood and other languages: fast Blood code, side by side"),
        ])

    // MARK: Games

    /// roblox-brain v3: the Roblox facts agents get wrong, checked against the live creator docs.
    static let brain = "TabooHarmony/roblox-brain"
    static let ashSkills = "AshExplained/roblox-skills"

    static let gamedevSkills = "gamedev-skills/awesome-gamedev-agent-skills"
    /// Offered to the engine kits: seeded levels, wave function collapse, noise terrain, loot tables.
    static let proceduralGen = ProposedSkill(name: "procedural-gen", repo: gamedevSkills,
                                             why: "Seeded levels, wave function collapse, and noise terrain, for a game that generates its world")
    static let waveFunctionCollapse = Reference("mxgmn/WaveFunctionCollapse",
                                                "Wave function collapse: levels and towns grown from one small example. Only if the game generates its levels")

    static let roblox = StarterKit(
        id: "roblox-game", title: "Roblox Game", summary: "Luau game in Git with Rojo and roblox-brain's skills, built in vertical slices and playtested in Studio",
        category: .games, stack: ["Roblox", "Luau", "Rojo"], tools: ["rokit", "rojo", "asphalt", "rocale-cli"],
        prompt: """
        # {name}: a Roblox game

        This is a Roblox experience: Luau scripts running in Roblox Studio and on Roblox servers. Not Unity, Godot, \
        Unreal, or C#; don't plan or install anything for another engine.

        ## What it is
        {idea}

        ## How the project works
        - Code lives in this Git repository, not only in the cloud place. A Rojo project (`default.project.json`) maps \
        `src/` into the place and is the source of truth for code: a Studio edit to a script Rojo maps is overwritten on \
        the next sync, so change code here. Maps, terrain, and art stay in Studio (or `.rbxm` files). Use Rojo 7.7.1 or \
        later: Studio has saved asset references as Content since November 2026, and older Rojo breaks them.
        - Pin the toolchain with Rokit in `rokit.toml` (Rojo, Wally, Lune, selene, StyLua, luau-lsp) and run \
        `rokit install`. Aftman and Foreman are older; do not use them. Packages come from Wally: commit `wally.lock`, \
        not `Packages/`. Generate `sourcemap.json` with `rojo sourcemap` so luau-lsp checks requires and instance paths. \
        `roblox-tooling` covers all of this.
        - Layout: authoritative game logic in ServerScriptService (`src/server`, `*.server.luau`), shared modules and \
        remotes in ReplicatedStorage (`src/shared`), client code and UI in StarterPlayerScripts and StarterGui \
        (`src/client`, `*.client.luau`). Never put `.client.luau` under ReplicatedStorage. Modules have an Init/Start \
        lifecycle. Typed Luau (`--!strict`) everywhere. Knit is archived; use plain modules or Sleitnick's RbxUtil packages.
        - Treat every remote payload as untrusted: check its types and ranges on the server, and rate-limit it. The \
        server decides damage, currency, and inventory; the client only asks.
        - Data goes through one DataStore module with session locking, retries, and a schema version.
        - Game rules live in pure modules with their dependencies passed in, so they can be tested outside a running game.
        - Tests use Jest Roblox (`roblox/jest` and `roblox/jest-globals` from Wally as dev dependencies, specs in \
        `__tests__/*.spec.luau`). To run them without opening Studio, `rocale-cli run` (Roblox/rocale-cli, pinned with \
        Rokit) builds the Rojo project and runs it through Open Cloud on a separate test place. It needs an Open Cloud \
        key in `ROBLOX_API_KEY` with `luau-execution-sessions:write` and `universe-places:write`, and the test place's \
        universe and place ids: ask me for them, take the key only from the environment, and never write it to a file. \
        Open Cloud limits how often it runs, so batch the specs into one run.
        - Images, sounds, and models you make live as files under `assets/` and reach the game through Asphalt \
        (jackTabsCode/asphalt, `rokit add jacktabscode/asphalt`, configured in `asphalt.toml`): it generates the Luau \
        that references them and records uploads in `asphalt.lock.toml`, which is committed. Check with `asphalt sync \
        debug` or `asphalt sync cloud --dry-run`. Uploads to Roblox are permanent: ask me before `asphalt sync` uploads.
        - Design for phones first: touch controls, safe areas, UI that scales, and a gamepad path.
        - No third-party Creator Store asset or model goes in without a security check for hidden scripts.
        - Studio has a built-in MCP server. Connect it for this project only, from ForgeDeck's MCP tab or with Roblox's \
        `roblox-get-started` skill (`npx skills add Roblox/roblox-studio-agent-plugin --skill roblox-get-started`; \
        `claude mcp add --scope local`). `roblox-studio-mcp` says how to use it to playtest, read the Output, drive the \
        character, and capture screenshots and video. If it is not connected, say what to playtest and wait for me.

        ## Studio windows
        Every `.rbxl` you open is another Studio window, and each one saves on its own. A new place file per task \
        (`Task7Home.rbxl`, `Task7Verify.rbxl`) leaves a stack of windows, some saved and some not, and work lost in \
        the wrong one. So:
        - Each place in the experience has ONE working copy: a file in the repository or the published place opened \
        from Studio. The first task lists them under `## Places` in `AGENTS.md` and `CLAUDE.md`. Map, terrain, and art changes \
        are saved only there.
        - Before opening anything, call `list_roblox_studios`. When the place is already open, use that window's \
        `studio_id`. Never open a second copy of a place that is open. A window opened after the MCP server started \
        can be missing from the list: restart the MCP connection and list again before opening anything.
        - Open a working place only when it is not open, once (`open -a RobloxStudio <file>`), then list again to get \
        its `studio_id`. Code reaches it through `rojo serve` and the Rojo plugin, not by rebuilding the place.
        - `rojo build -o build/<name>.rbxl` is a build check. Never open its output, save into it, or copy it over a \
        working place. Don't make a new place file to test a task: run rule tests with `rocale-cli` when it is set up, \
        and playtest in the working place.
        - Save with `save_place` to the working place, after stopping a playtest you started.
        - When more windows are open than places, don't guess and don't close them: tell me which windows are open, \
        which one you used, and which hold unsaved changes, and wait for me.
        - In your checkpoint, name the window you used and whether you saved it.

        ## Roblox skills
        The `roblox-*` skills come from roblox-brain v3 (TabooHarmony/roblox-brain): short files holding only the Roblox \
        facts agents get wrong from memory, checked against the live creator docs. Prefer them over memory for Roblox APIs, \
        limits, and defaults. Agents skip installed skills on quick edits, so the first task adds this to both `CLAUDE.md` \
        and `AGENTS.md`, word for word:

        ```markdown
        ## Roblox skills
        Before changing, fixing, reviewing or planning anything in this Roblox project:
        1. Load every `roblox-*` skill that matches the task (for example `roblox-ui` for menus, `roblox-data` for saves, `roblox-networking` for remotes).
        2. Read the whole `SKILL.md`.
        Prefer the skills over memory for Roblox APIs; say which skills you loaded.

        ## Studio windows
        - At most one Studio window per place. One working copy per place, listed under Places below. Save map and art changes only there, with `save_place`.
        - Call `list_roblox_studios` first and reuse an open window's `studio_id`. Never open a second copy of an open place. A window missing from the list: restart the MCP connection, don't open another.
        - Never open or save into a `rojo build` output, and never make a new place file to test a task.
        - More windows open than places: list them, say which has unsaved changes, and ask before going on.
        ```

        roblox-brain has more skills for when a slice needs them: `roblox-architecture`, `roblox-input`, `roblox-physics`, `roblox-npc-ai`, `roblox-camera`, \
        `roblox-animation-vfx`, `roblox-audio`, `roblox-text`, `roblox-building`, `roblox-performance`, `roblox-growth`, \
        `roblox-analytics`, `roblox-monetization`, `roblox-cloud`, and `roblox-publish-checklist`. Add one with \
        `npx skills add TabooHarmony/roblox-brain --skill <name>` and say so in your checkpoint. Don't install roblox-brain \
        v2 names (`roblox-luau-core`, `roblox-gui`, `roblox-testing`, `roblox-server-data` and the like) or another \
        library's skill with the same name: two versions of the same advice disagree.

        ## How to build it
        Fun first, then the rules that keep it safe and the polish that keeps players. Name the skill each task uses.
        1. Design, before any code (`roblox-game-ideas`, `roblox-genre-patterns`). Write `GAME.md`, one page: the player \
        fantasy in one sentence; the 30-second core loop (what the player does, what they get, why they do it again); \
        the 5-minute session; what hooks a new player in the first 60 seconds; what brings them back tomorrow; and two \
        or three popular Roblox games in this genre, the loop each one uses, and what this game does differently. If \
        something important is missing, ask me up to four questions. In the same task, add the Roblox skills note to \
        `CLAUDE.md` and `AGENTS.md` with a `## Places` list under it, so every later task follows the rules from the \
        start. Then stop and wait for my approval of `GAME.md`.
        2. Greybox the core loop: Rokit, the Rojo project, and `--!strict` Luau, then the loop in plain parts with no \
        art, menus, saving, or shop. Playtest it yourself (`roblox-playtest-qa`): start play, walk the character and \
        press its keys through Studio MCP (`character_navigation`, `user_keyboard_input`), and record a short clip \
        (`video_capture`). Judge it against `GAME.md`: does a new player know what to do within 10 seconds, and does \
        the loop make them want one more go? Show me the clip and an honest verdict. If it isn't fun yet, change the \
        loop before building on it.
        3. Once I say the loop works: the rest of the toolchain (Wally, selene, StyLua, luau-lsp, and the test runner, \
        with `roblox-tooling` and `roblox-debugging`), so every later task can be checked. Then slices that each end \
        playable: progression, saving, UI polish, then monetization. Build them with `roblox-luau` for code, \
        `roblox-networking` for remotes, `roblox-ui` for screens, and `roblox-data` for saving, and check remotes, \
        purchases, and the economy with `roblox-security`.
        4. Every slice gets a feel pass (`roblox-animation-audio-feedback`): each player action answers with sound, \
        motion, and an effect (tweens, particles, a camera kick, numbers that pop), every reward looks and sounds like \
        one, and it all stays cheap on phones.
        5. End each slice with tests for the rules and a playtest through Studio on desktop and a phone-sized view, \
        with the Output clean and a clip of what is new.

        {references}

        ## Done means
        `selene src`, `stylua --check src`, and luau-lsp report nothing, the tests pass, `rojo build -o build.rbxl` \
        succeeds, and the slice works in a playtest you recorded, with its feel pass done. Commit after each working slice with a message that says what a \
        player can now do. Never publish the place or change its live settings; I do that in Studio.
        """,
        skills: [
            ProposedSkill(name: "roblox-game-ideas", repo: ashSkills,
                          why: "Shapes the idea into a core loop, a first session that hooks, and reasons to come back"),
            ProposedSkill(name: "roblox-genre-patterns", repo: ashSkills,
                          why: "What works in each Roblox genre: simulator, tycoon, obby, tower defense, horror, and more"),
            ProposedSkill(name: "roblox-animation-audio-feedback", repo: ashSkills,
                          why: "Juice: animation, sound, VFX, and reward feedback that make each action feel good, cheap on phones"),
            ProposedSkill(name: "roblox-playtest-qa", repo: ashSkills,
                          why: "Playtests through Studio MCP for first-session fun, mobile UX, errors, and progression"),
            ProposedSkill(name: "roblox-tooling", repo: brain,
                          why: "Rojo, Rokit, Wally, selene, StyLua, Lune, luau-lsp, and CI, with the traps that break syncs and uploads"),
            ProposedSkill(name: "roblox-luau", repo: brain,
                          why: "Task scheduling, connection leaks, metatables, buffers, and strict mode"),
            ProposedSkill(name: "roblox-networking", repo: brain,
                          why: "Remote limits, ordering, drops, and checking every argument on the server"),
            ProposedSkill(name: "roblox-security", repo: brain,
                          why: "Duplication, purchases, admin, place access, exploit detection, and bans"),
            ProposedSkill(name: "roblox-data", repo: brain,
                          why: "DataStore, MemoryStore, and MessagingService traps and quotas"),
            ProposedSkill(name: "roblox-ui", repo: brain,
                          why: "Safe areas, scaling, clipping, gamepad focus, console, and backpack limits"),
            ProposedSkill(name: "roblox-debugging", repo: brain,
                          why: "Live-only bugs, logs, the debugger, TestService, Jest, and test runs in CI"),
            ProposedSkill(name: "roblox-studio-mcp", repo: brain,
                          why: "Studio's built-in MCP server: setup, every tool, playtests, the Output, and screenshots"),
        ],
        references: [
            Reference("rojo-rbx/rojo", "The Rojo project format and `rojo init` templates"),
            Reference("Quenty/NevermoreEngine", "A large, maintained Rojo and Wally codebase: packages, services, and tests"),
            Reference("Sleitnick/RbxUtil", "Small, maintained utility packages (Signal, Trove, Comm) instead of the archived Knit"),
            Reference("Roblox/creator-docs", "Roblox's own documentation, for the current engine APIs"),
            Reference("Roblox/jest-roblox", "Roblox's port of Jest: specs, matchers, mocks, and running in Open Cloud"),
            Reference("Roblox/rocale-cli", "Builds a Rojo project and runs it through Open Cloud Luau Execution, with no Studio window"),
            Reference("jackTabsCode/asphalt", "Assets as files in Git, uploaded to Roblox and referenced from generated Luau"),
        ])

    static let unity = StarterKit(
        id: "unity-game", title: "Unity Game", summary: "Unity 6.3 LTS in C#, with the Input System, tests, and command line builds",
        category: .games, stack: ["Unity", "C#"], tools: ["unity"],
        prompt: """
        # {name}: a Unity game

        ## What it is
        {idea}

        ## How to build it
        - Unity 6.3 LTS (6000.3) with URP, created and driven with the `unity` command line (`unity-cli` skill). Use \
        Unity's own `using-unity` skill to find the right Unity skill for each job.
        - C# that follows `unity-csharp-scripting`: serialized private fields, no work in Update that can be event-driven, \
        every .cs file with its .meta, and nothing renamed without its meta. Data in ScriptableObjects \
        (`unity-scriptableobjects`); input through the Input System with an actions asset (`unity-input-system`).
        - Assembly definitions for game code and tests. EditMode tests for logic and PlayMode tests for the core loop.
        - Source control: a Unity .gitignore, Git LFS for large binary assets, and text serialization for scenes and prefabs.
        - To see the game, not only compile it, use the `unity` CLI's MCP server (`unity mcp`, in ForgeDeck's MCP tab): \
        it drives the editor that has this project open, for play mode, captures, and tests. Reuse that editor; don't \
        open the project in a second one.
        - 3D models are glTF or GLB where the pipeline allows: `npx @gltf-transform/cli@4.5.1 inspect <file>` shows \
        what makes one heavy before it goes in.
        - Do not publish builds or change store or Unity Cloud settings; tell me what to do.

        ## Plan
        Start with the smallest playable version of the core loop in one scene, then add to it in slices that each end \
        playable. If something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `unity test . --mode EditMode` and `unity test . --mode PlayMode` pass, `unity build` succeeds with no new \
        warnings, and the slice plays from the first scene. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "unity", plugin: "unity", marketplace: official,
                          why: "Unity's official plugin: the using-unity index of Unity's own skills", includes: ["skills"]),
            ProposedSkill(name: "unity-cli", repo: "Unity-Technologies/skills", why: "Create, test, and build the project from the command line"),
            ProposedSkill(name: "unity-csharp-scripting", repo: "gamedev-skills/awesome-gamedev-agent-skills",
                          why: "MonoBehaviour lifecycle, serialization, and .meta discipline"),
            ProposedSkill(name: "unity-input-system", repo: "gamedev-skills/awesome-gamedev-agent-skills",
                          why: "Input actions, action maps, and control schemes"),
            ProposedSkill(name: "unity-scriptableobjects", repo: "gamedev-skills/awesome-gamedev-agent-skills",
                          why: "Game data and events in ScriptableObjects"),
            ProposedSkill(name: "unity-physics", repo: "gamedev-skills/awesome-gamedev-agent-skills", why: "Rigidbodies, colliders, and physics queries"),
            ProposedSkill(name: "unity-build-pipeline", repo: "gamedev-skills/awesome-gamedev-agent-skills", why: "Build profiles and command line builds"),
            proceduralGen,
        ],
        references: [
            Reference("Unity-Technologies/com.unity.multiplayer.samples.coop", "Boss Room: a complete game with production structure"),
            Reference("Unity-Technologies/game-programming-patterns-demo", "Small examples of the common game programming patterns"),
            Reference("UnityTechnologies/InputSystem_Warriors", "Input System action maps and local multiplayer"),
            Reference("game-ci/unity-builder", "Building and testing Unity in CI"),
            waveFunctionCollapse,
        ])

    static let unreal = StarterKit(
        id: "unreal-game", title: "Unreal Game", summary: "Unreal Engine 5.9 in C++ and Blueprints, driven through Unreal's own MCP server",
        category: .games, stack: ["Unreal Engine", "C++", "Blueprints"], tools: ["xcodebuild", "git-lfs"],
        prompt: """
        # {name}: an Unreal Engine game

        This is an Unreal Engine 5 game. Not Unity, Godot, or Roblox; don't plan or install anything for another engine.

        ## What it is
        {idea}

        ## How the project works
        - Unreal Engine 5.9, installed from the Epic Games Launcher (usually under `/Users/Shared/Epic Games/UE_5.9`), \
        as a C++ project. Xcode builds the C++ on this Mac.
        - Game rules, components, and the Gameplay Framework classes are C++ (`unreal-cpp-gameplay`): text you can read, \
        diff, and review. Blueprints (`unreal-blueprints`) subclass them for content, tuning, and wiring only, so logic \
        doesn't hide in binary assets nobody can diff. Input through Enhanced Input assets (`unreal-enhanced-input`).
        - Unreal's built-in MCP server (Unreal MCP, in ForgeDeck's MCP tab) works in the open editor: levels, actors, \
        assets, Blueprints, and play-in-editor. Use it to place things and to play the slice, and read the Output Log \
        after each play. It runs only while the editor has this project open; reuse that editor, don't open a second one.
        - Source control: Unreal's `.gitignore` (Binaries, Intermediate, Saved, DerivedDataCache stay out), and Git LFS \
        for `.uasset`, `.umap`, and other binaries. Name assets with Unreal's prefixes (BP_, IA_, IMC_, M_, SM_, T_).
        - Automation tests (`IMPLEMENT_SIMPLE_AUTOMATION_TEST`, or Functional Tests for the core loop) for game rules, \
        runnable from the command line with `-nullrhi` so they don't need a window.
        - 3D models come in as FBX or glTF: `npx @gltf-transform/cli@4.5.1 inspect <file>` shows what makes one heavy \
        before it goes in. Assets you can use: made here, or with a license that allows it, listed in `CREDITS.md`.
        - Do not publish builds, upload to a store, or change Epic or Fab account settings; tell me what to do.

        ## Plan
        Start with the smallest playable version of the core loop in one level, then add to it in slices that each end \
        playable. If something important is missing, ask me up to four questions first. The first task sets up the C++ \
        project, Git LFS, the automation tests, and a command line build, so every later task can be checked.

        {references}

        ## Done means
        The C++ builds with no new warnings, the automation tests pass from the command line, the project packages with \
        `RunUAT BuildCookRun` (`unreal-packaging`), and the slice plays in the editor through Unreal MCP with no errors \
        in the Output Log. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "unreal-cpp-gameplay", repo: gamedevSkills,
                          why: "UCLASS and UPROPERTY, the Gameplay Framework, GC-safe pointers, Build.cs, and command line builds"),
            ProposedSkill(name: "unreal-blueprints", repo: gamedevSkills, why: "Blueprint classes, interfaces, and event dispatchers on top of C++"),
            ProposedSkill(name: "unreal-enhanced-input", repo: gamedevSkills, why: "Input Actions, Mapping Contexts, and remappable keys"),
            ProposedSkill(name: "unreal-packaging", repo: gamedevSkills, why: "Cooking and packaging with RunUAT BuildCookRun, and reading its logs"),
            ProposedSkill(name: "unreal-behavior-trees", repo: gamedevSkills, why: "Enemy and NPC AI with Behavior Trees and Blackboards"),
            ProposedSkill(name: "unreal-niagara", repo: gamedevSkills, why: "Particle effects with Niagara"),
            proceduralGen,
        ],
        references: [
            Reference("tomlooman/ActionRoguelike", "A complete co-op UE5 game in C++: project layout, the Gameplay Framework, and C++ with Blueprints on top"),
            Reference("tranek/GASDocumentation", "The Gameplay Ability System explained, if the game needs abilities, buffs, or cooldowns"),
            waveFunctionCollapse,
        ])

    static let godotPrompter = "jame581/GodotPrompter"

    static let godot = StarterKit(
        id: "godot-game", title: "Godot Game", summary: "Godot 4 in GDScript, with GodotPrompter's skills, GUT tests, and headless builds and screenshots",
        category: .games, stack: ["Godot", "GDScript"], tools: ["godot", "gdlint", "gdformat"],
        prompt: """
        # {name}: a Godot game

        This is a Godot 4 game. Not Unity, Roblox, or Unreal; don't plan or install anything for another engine.

        ## What it is
        {idea}

        ## How the project works
        - Godot 4.5 or later, in GDScript with static types, set up with `godot-project-setup`: assets, scenes, and \
        scripts in their own folders, autoloads kept few, and a Godot `.gitignore` (`.godot/` stays out of Git). Use C# \
        only if I ask for it; that needs the .NET build of Godot.
        - GodotPrompter's skills (the `godot-prompter` plugin) cover each system. Before building a new system, load the \
        matching skill (`state-machine`, `player-controller`, `save-load`, `godot-ui`, `input-handling`, and so on) and \
        say which you loaded. `godot-grill` settles open design decisions first.
        - `engine-guide` (htdt/godogen) has the build commands, headless capture to screenshots and video, and the traps \
        that pass a build and break at runtime: read its Godot guide before the first task.
        - Game rules live in plain scripts and Resources with no scene dependencies, so they can be tested headless.
        - The editor is optional: everything runs with `godot --headless --path .` (import, tests, export, capture). \
        When I have the editor open, don't open the project in a second editor.
        - Assets you can use: made here, or with a license that allows it, listed in `CREDITS.md`. `asset-gen` (godogen) \
        generates images, sprites, and sound; ask me before any paid generation, and take provider keys only from the \
        environment. Keep PNGs lean with `oxipng` and 3D models as glTF or GLB.

        ## Plan
        Start with the smallest playable version of the core loop in one scene, then add to it in slices that each end \
        playable. If something important is missing, ask me up to four questions first. The first task sets up the \
        project, GUT (`godot-testing`), gdlint and gdformat, and an export preset, so every later task can be checked.

        {references}

        ## Done means
        `gdlint` and `gdformat --check` report nothing, the GUT tests pass headless \
        (`godot --headless -s addons/gut/gut_cmdln.gd -gdir=res://test -gexit`), the project exports with \
        `godot --headless --export-release`, and a headless screenshot of the slice shows it working. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "godot-prompter", plugin: "godot-prompter", marketplace: godotPrompter,
                          why: "59 Godot 4 skills: project setup, state machines, controllers, UI, save and load, testing, and export"),
            ProposedSkill(name: "engine-guide", repo: "htdt/godogen",
                          why: "Godot build commands, headless screenshots and video, and the traps that break at runtime"),
            ProposedSkill(name: "asset-gen", repo: "htdt/godogen",
                          why: "Sprites, images, and sound for the game; paid providers only with your yes"),
            proceduralGen,
        ],
        references: [
            Reference("godotengine/godot-demo-projects", "Godot's official demos, one small project per feature"),
            Reference("bitwes/Gut", "GUT, the GDScript unit testing framework, and its command line runner"),
            Reference(godotPrompter, "The skills themselves, with worked GDScript and C# examples"),
            waveFunctionCollapse,
        ])

    static let phaser = StarterKit(
        id: "phaser-game", title: "Web Game", summary: "A browser game with Phaser 4, Vite, and TypeScript, playable on phones",
        category: .games, stack: ["Phaser", "TypeScript", "Vite"], tools: ["node", "npm"],
        prompt: """
        # {name}: a browser game

        ## What it is
        {idea}

        ## How to build it
        - Phaser 4 with TypeScript and Vite, created with `npm create @phaserjs/game@latest`. Use Phaser's own skills, \
        and `v4-new-features` wherever you would reach for a Phaser 3 habit: much of what you remember is Phaser 3.
        - One scene per state (boot, preload, menu, game, game over), assets loaded in preload, and game rules in plain \
        TypeScript modules that can be tested without a canvas.
        - Plays on phones: the Scale Manager fits the screen, touch input works everywhere keyboard input does, and the \
        game pauses when the tab is hidden.
        - Assets you can use: made here, or with a license that allows it, listed in `CREDITS.md`.

        ## Plan
        Start with the smallest playable version of the core loop, then add to it in slices that each end playable. If \
        something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npx tsc --noEmit`, the unit tests, and `npm run build` pass, and a Playwright test loads the game, sees the \
        canvas render, and finds no console errors. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "game-setup-and-config", repo: "phaserjs/phaser", why: "Phaser's own skill for the game config, renderer, and boot"),
            ProposedSkill(name: "scenes", repo: "phaserjs/phaser", why: "Scene lifecycle, switching, and passing data"),
            ProposedSkill(name: "physics-arcade", repo: "phaserjs/phaser", why: "Arcade physics bodies, colliders, and overlaps"),
            ProposedSkill(name: "input-keyboard-mouse-touch", repo: "phaserjs/phaser", why: "Keyboard, pointer, and touch input"),
            ProposedSkill(name: "scale-and-responsive", repo: "phaserjs/phaser", why: "Fitting the game to any screen, phones included"),
            ProposedSkill(name: "v4-new-features", repo: "phaserjs/phaser", why: "What changed in Phaser 4, so the agent does not write Phaser 3"),
            playwright,
        ],
        references: [
            Reference("phaserjs/template-vite-ts", "The official Vite and TypeScript template"),
            Reference("phaserjs/examples", "Hundreds of small, working examples by feature"),
            Reference("phaserjs/phaser-by-example", "Complete small games, explained"),
        ])

    static let threeJS = StarterKit(
        id: "threejs-game", title: "3D Web Game", summary: "A 3D browser game with three.js, Vite, and TypeScript, checked in a real browser",
        category: .games, stack: ["three.js", "TypeScript", "Vite"], tools: ["node", "npm"],
        prompt: """
        # {name}: a 3D browser game

        This is a three.js game that runs in the browser. Not Phaser, Unity, Godot, or Unreal; don't plan or install \
        anything for another engine.

        ## What it is
        {idea}

        ## How to build it
        - three.js r187 or later with TypeScript and Vite, scaffolded with `npm create vite@latest . -- --template vanilla-ts`, \
        with `three` and `@types/three` on the same release. Read `engine-guide` (htdt/godogen) and its three.js guide \
        before the first task: the project shape, the traps that fail silently, and how to capture the game. three \
        changes every month: when the console warns about a deprecation, follow it, and read `node_modules/three` \
        rather than trusting memory.
        - three is a renderer, not an engine: game rules, physics, input, UI, and audio are yours. Game rules live in \
        plain TypeScript modules with no three.js imports, so they can be unit tested. Physics with \
        `@dimforge/rapier3d-compat` when the game needs it.
        - Cameras: `camera-controls` (yomotsu) for orbit, follow, and smooth moves between views, instead of hand-rolled \
        lerps. A capture mode (a query flag) stops the loop and steps one fixed frame at a time, so screenshots and \
        video are steady.
        - Plays on phones: the canvas fits the screen at a capped pixel ratio, touch works everywhere keyboard and mouse \
        do, and the game pauses when the tab is hidden. Watch draw calls and texture sizes (`threejs-performance`).
        - 3D models are GLB: `npx @gltf-transform/cli@4.5.1 inspect <file>` shows what makes one heavy, and \
        `optimize` shrinks it. Assets you can use: made here, or with a license that allows it, listed in `CREDITS.md`.

        ## Plan
        Start with the smallest playable version of the core loop in one scene, then add to it in slices that each end \
        playable. If something important is missing, ask me up to four questions first.

        {references}

        ## Done means
        `npx tsc --noEmit`, the unit tests, and `npm run build` pass, and a Playwright test loads the game, waits for \
        the first rendered frame, takes a screenshot that shows the slice working, and finds no console errors. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "engine-guide", repo: "htdt/godogen",
                          why: "The three.js project shape, the traps that fail silently, and steady headless screenshots and video"),
            ProposedSkill(name: "threejs-fundamentals", repo: "CloudAI-X/threejs-skills", why: "Scenes, cameras, the renderer, the loop, and cleanup"),
            ProposedSkill(name: "threejs-loaders", repo: "CloudAI-X/threejs-skills", why: "Loading GLB models, textures, and environments"),
            ProposedSkill(name: "threejs-materials", repo: "CloudAI-X/threejs-skills", why: "PBR materials and how they react to light"),
            ProposedSkill(name: "threejs-lighting", repo: "CloudAI-X/threejs-skills", why: "Physical lights and shadows that cover the play area"),
            ProposedSkill(name: "threejs-animation", repo: "CloudAI-X/threejs-skills", why: "Skeletal animation, mixers, and blending"),
            ProposedSkill(name: "threejs-interaction", repo: "CloudAI-X/threejs-skills", why: "Raycasting, pointer and touch input, and controls"),
            ProposedSkill(name: "threejs-performance", repo: "CloudAI-X/threejs-skills", why: "Draw calls, instancing, and keeping phones at frame rate"),
            proceduralGen,
            playwright,
        ],
        references: [
            Reference("mrdoob/three.js", "The examples folder: hundreds of small, working scenes by feature, and their addons"),
            Reference("yomotsu/camera-controls", "Smooth orbit, follow, and cinematic camera moves; its examples show each one"),
            waveFunctionCollapse,
        ])

    // MARK: Game-Anything

    static let gameAnythingRepo = "HKUDS/Game-Anything"

    static let gameAnything = StarterKit(
        id: "game-anything", title: "Learning Game",
        summary: "A browser game that teaches a topic through its rules, made with Game-Anything",
        category: .games, stack: ["Game-Anything", "HTML", "JavaScript"], tools: ["node", "npm", "npx"],
        prompt: """
        # {name}: a learning game made with Game-Anything

        This is a browser game made with Game-Anything (github.com/HKUDS/Game-Anything, MIT): a harness that turns a \
        topic into game rules and checks the result in a real browser. Its `ga` command and skills decide the workflow; \
        follow them rather than building the game by hand.

        ## What it is
        {idea}

        ## Setting up
        - Node.js 20.10 or later. Set up the workspace in this folder with `npx --yes game-anything@latest init`. Rerunning \
        it resumes an interrupted setup. It downloads npm packages and a headless Chromium, and may fetch Python, uv, or \
        FFmpeg: say what it installed, and ask me before it installs anything outside this folder.
        - Check it with `npx --no-install ga doctor --require-browser`. Use `npx --no-install ga …` for every command.
        - The installer also writes its skills (`game-anything`, `ga-guided`, `ga-start`, and the `ga-*` craft skills) into \
        this workspace. When a skill is already there, keep the copy init writes.
        - `.ga-tmp/`, `node_modules/`, `.venv/`, and build output stay out of Git: check `.gitignore` covers them.

        ## How to build it: Guided mode
        Use `ga start . "<the brief>" --mode guided` and follow its stages (`ga next .` shows the current one):
        1. Clarify: record the audience, levels, and platforms in `requirements.json`, and the deciding rules of the topic, \
        with their sources, in `design/knowledge.json`. The rules must be correct: they are what the player learns. \
        Pass `ga spec-check . --lint`.
        2. Style: show me the style mock-up and wait for my approval, then `ga checkpoint . style`.
        3. Pick the template that fits (logic-puzzle, branching-story, card-duel, timing-arcade, tower-defense, city-builder, \
        and others: see `ga help --all` and modes/guided/templates), and adopt it with `ga init . --adopt --id <slug> --title "<title>" --template <id>`.
        4. The first two minutes: a greybox that plays, then `ga checkpoint . greybox`.
        5. Slices that each end playable, previewed with `ga serve .`.
        6. Asset generation with a paid provider (`ga assets gen`) only after I say yes. A provider key comes from the \
        environment, never from a file in this folder.

        ## Plan
        Each stage above is one or more tasks, in that order, and each task ends with the game playable or the stage's \
        check passing. If the topic, the audience, or the length is unclear, ask me up to four questions first.

        {references}

        ## Done means
        `ga spec-check . --lint` and `ga verify .` pass (its report is `qa/verification.json`), and the unit tests for the \
        topic's rules pass. `ga pack .` is fine for a local build; don't run `ga publish`, push, or deploy. \(doneLine)
        """,
        skills: [
            ProposedSkill(name: "game-anything", repo: gameAnythingRepo, why: "Game-Anything's handbook: the stages, the ga commands, and the files it checks"),
            ProposedSkill(name: "ga-guided", repo: gameAnythingRepo, why: "Guided mode: concept, style, and playable checkpoints in order"),
            ProposedSkill(name: "ga-start", repo: gameAnythingRepo, why: "Starting a project from a brief and picking the mode"),
            ProposedSkill(name: "ga-domain", repo: gameAnythingRepo, why: "Turning the topic into correct, sourced game rules"),
            ProposedSkill(name: "ga-game-design", repo: gameAnythingRepo, why: "The core loop, goals, and difficulty curve"),
            ProposedSkill(name: "ga-level-design", repo: gameAnythingRepo, why: "Levels that teach one idea at a time"),
            ProposedSkill(name: "ga-ux-flow", repo: gameAnythingRepo, why: "Menus, onboarding, and feedback a first-time player follows"),
            ProposedSkill(name: "ga-qa", repo: gameAnythingRepo, why: "What ga verify checks, and how to fix what it finds"),
            playwright,
        ],
        references: [
            Reference(gameAnythingRepo, "The harness itself: its README, modes/guided, and the templates under modes/guided/templates"),
        ])
}
