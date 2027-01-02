import AppKit
import ForgeDeckKit
import IOKit.pwr_mgt
import SwiftUI

/// Screenshot mode for agents.
///   FORGEDECK_HOME=/tmp/fd APP_SEED=demo APP_SNAPSHOT=/tmp/shots ForgeDeck
/// writes <page>-light.png and <page>-dark.png for every page, tab, sheet, and Settings tab, then quits.
/// APP_SNAPSHOT_PAGES=overview,product-overview limits the pages. APP_SNAPSHOT_SIZE=1050x700 sets the window size.
enum Snapshot {
    struct Shot {
        var name: String
        var wait: Double = 0.7
        var prepare: @MainActor (AppModel) -> Void
        /// Runs after the capture, to undo what only this shot needs, so later shots look as they would.
        var cleanup: (@MainActor (AppModel) -> Void)?
    }

    /// Agents board rows for the screenshot: one waiting on you, one out of usage with a switch suggested, one working.
    static func sampleBoard(_ model: AppModel) -> [AgentBoardRow] {
        let products = Array(model.products.prefix(3))
        guard products.count == 3 else { return [] }
        return [
            AgentBoardRow(id: "a", productID: products[0].id, productName: products[0].name, planName: "Dark mode", stepID: "2", stepTitle: "Theme tokens",
                          program: "codex", state: .outOfUsage(resetsAt: .now.addingTimeInterval(9_000)), since: .now.addingTimeInterval(-240), left: 0,
                          suggestion: .switchTo(.init(program: "agy", left: 64, reason: "agy has 64% left")), isDemo: true),
            AgentBoardRow(id: "b", productID: products[1].id, productName: products[1].name, planName: "Saved searches", stepID: "1", stepTitle: "Search index",
                          program: "claude", state: .waitingOnYou("Keep the old index while the new one builds?"), since: .now.addingTimeInterval(-120), left: 41, isDemo: true),
            AgentBoardRow(id: "c", productID: products[2].id, productName: products[2].name, planName: "Billing", stepID: "3", stepTitle: "Invoice emails",
                          program: "agy", state: .working, since: .now.addingTimeInterval(-1_500), left: 72, isDemo: true),
            AgentBoardRow(id: "d", productID: products[0].id, productName: products[0].name, planName: "", stepID: "", stepTitle: "Claude Code",
                          program: "claude", state: .yourTurn, since: .now.addingTimeInterval(-300), left: 41, isDemo: true, isSession: true),
            AgentBoardRow(id: "e", productID: nil, productName: "Forge Remote", planName: "", stepID: "", stepTitle: "",
                          program: "claude", state: .working, since: .now.addingTimeInterval(-3_600), left: 41, isSession: true),
        ]
    }

    static func shots(_ model: AppModel) -> [Shot] {
        let lumen = model.products.first { $0.slug == "lumen" } ?? model.products.first
        var shots: [Shot] = [
            Shot(name: "overview") { $0.route = .overview },
            Shot(name: "forgemaster") { $0.route = .forgemaster },
            Shot(name: "projects") { $0.route = .projects },
            Shot(name: "overview-agents") { model in
                model.route = .overview
                model.sheet = nil
                model.groupProposals = []
                model.boardSample = sampleBoard(model)
                model.overseerLog = [OverseerEvent(at: .now.addingTimeInterval(-600), text: "Lumen: Codex ran out of usage; continued with agy from a WIP commit")]
                var settings = model.overseerSettings
                if let plan = model.products.lazy.compactMap({ product in product.plans?.first.map { (product, $0) } }).first {
                    settings.queue = [.init(productID: plan.0.id, planID: plan.1.id)]
                    settings.queueStartsAt = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: .now)
                    settings.queueActive = true
                }
                model.overseerSettings = settings
            },
            Shot(name: "forgemaster-busy") { $0.route = .forgemaster },
            Shot(name: "sheet-group-proposals") { model in
                model.boardSample = nil
                model.overseerSettings = OverseerSettings()
                model.groupProposals = model.products.prefix(3).enumerated().map { index, product in
                    ForgeMaster.GroupProposal(productID: product.id, from: product.group, to: index == 0 ? "Client Work" : "Games")
                }
                model.sheet = .groupProposals
            },
            Shot(name: "remote-product") { model in
                // A paired Mac running a plan: its section above Products, and the product's page with the agent's lines.
                model.groupProposals = []
                model.portfolio.settings.remoteHost = RemoteHostLink(alias: "studio.local", deviceID: UUID(), hostName: "Studio Mac")
                var products = model.products.prefix(3).map { product -> RemoteProduct in
                    var shared = RemoteProduct.from(product)
                    shared.status = model.badge(product).label
                    shared.tone = model.badge(product).tone
                    shared.plans = []
                    shared.issues = (product.issues ?? []).filter { !$0.isDone }.prefix(3).map { RemoteIssue(id: $0.id.uuidString, title: $0.title, addedAt: $0.createdAt) }
                    shared.actions = product.recipes.prefix(3).map(\.label)
                    shared.git = RemoteGit(branch: "main", sha: "9f3c2a1b7e4d5c6a8b0f", subject: "Follow the system color scheme in the embed",
                                           committedAt: .now.addingTimeInterval(-1800), ahead: 2, uncommitted: 4)
                    return shared
                }
                if let first = model.products.first, let plan = (first.plans ?? []).first(where: { $0.steps.count >= 4 }) {
                    var running = plan
                    running.phase = .executing
                    running.steps[0].doneAt = .now
                    running.steps[1].doneAt = .now
                    let statuses: [String: (String, Tone)] = [running.steps[2].id: ("Working", .accent), running.steps[3].id: ("Next", .accent)]
                    var shared = RemotePlan.detailed(running, status: { $0.isDone ? ("Done", .ok) : statuses[$0.id] ?? ("Not started", .muted) },
                                                     now: ("Task 3 of \(running.chosenSteps.count): \(running.steps[2].shownTitle) · Claude Code · Waiting on you", .warn),
                                                     running: true, waitingOnYou: true,
                                                     tail: ["Edited src/embed/theme.ts (+42 −7)", "Ran npm test: 118 passed", "",
                                                            "Use the system color scheme when data-theme is missing?", "❯ 1. Yes, follow prefers-color-scheme", "  2. No, default to light"])
                    shared.autoContinue = true
                    var drafting = RemotePlan(id: UUID(), name: "Offline mode for the embed", phase: "planning", steps: [])
                    drafting.startWhenReady = true
                    drafting.autoContinue = true
                    products[0].plans = [shared, drafting]
                    products[0].waiting = ["Asks you"]
                    products[0].terminals = [
                        RemoteTerminal(id: UUID().uuidString, title: "Task 3: \(running.steps[2].shownTitle)", agent: "claude", running: true, waitingOnYou: true,
                                       startedAt: .now.addingTimeInterval(-1260), planID: running.id, tail: shared.tail),
                        RemoteTerminal(id: UUID().uuidString, title: "Plan: Offline mode for the embed", agent: "codex", running: true,
                                       startedAt: .now.addingTimeInterval(-180), tail: ["Reading src/embed/cache.ts", "Reading src/embed/sync.ts", "Writing .forgedeck/plan.json"]),
                        RemoteTerminal(id: UUID().uuidString, title: "npm run dev", agent: nil, running: true, startedAt: .now.addingTimeInterval(-5400)),
                    ]
                }
                model.remoteSnapshot = RemoteMacSnapshot(hostName: "Studio Mac", access: .run, products: products)
                model.remoteProducts = products
                model.remoteCheckedAt = .now
                model.remoteProblem = nil
                // This Mac's checkouts of the same projects: behind on the first, ahead on the second, diverged on the third.
                let positions: [MachineComparison.Position] = [.thereAhead(2), .hereAhead(1), .diverged(here: 1, there: 3)]
                model.remoteComparisons = Dictionary(uniqueKeysWithValues: zip(model.products.prefix(3), positions).map { product, position in
                    var checkout = LocalCheckout()
                    checkout.name = product.slug
                    let counterpart = RemoteCounterpart(productID: product.id, productName: product.name, checkout: checkout, byName: false)
                    return (product.slug, MachineComparison(position: position, counterpart: counterpart, hereHead: "4e8d0b2", hereBranch: "main",
                                                            thereBranch: "main", hereUncommitted: position == .hereAhead(1) ? 0 : 1, thereUncommitted: 4,
                                                            fetched: true, key: ""))
                })
                if let slug = products.first?.slug { model.route = .remote(slug) }
            },
            Shot(name: "sheet-transfer") { model in
                model.groupProposals = []
                let link = RemoteHostLink(alias: "studio.local", deviceID: UUID(), hostName: "Studio Mac")
                model.portfolio.settings.remoteHost = link
                guard var product = model.products.first else { return }
                product.isDemo = false
                var checkout = LocalCheckout()
                checkout.name = "lumen"
                checkout.path = "/Users/you/Developer/lumen"
                let scan = ProjectTransfer.Scan(folder: URL(fileURLWithPath: checkout.path), entries: [], files: 1284, bytes: 48_300_000,
                                                skippedFolders: ["node_modules", "web/node_modules", ".next"], skippedEnvFiles: [".env", ".env.local"])
                var tree = LocalCheckout()
                tree.name = "lumen-dark-mode"
                let prepared = ProjectTransfer.Prepared(product: product, folders: [(checkout, scan)],
                                                        leftOut: [(tree.name, "a git worktree")])
                model.sheet = .confirm(model.transferConfirmation(prepared, to: link))
            },
            Shot(name: "sheet-remote-plans") { model in
                model.groupProposals = []
                model.portfolio.settings.remoteHost = RemoteHostLink(alias: "studio.local", deviceID: UUID(), hostName: "Studio Mac")
                model.remoteCheckedAt = .now
                model.remoteProblem = nil
                model.remoteProducts = model.products.prefix(2).map { product in
                    var shared = RemoteProduct.from(product)
                    if shared.plans.isEmpty, let plan = product.plans?.first { shared.plans = [RemotePlan.from(plan)] }
                    return shared
                }
                model.sheet = .remotePlans
            },
            Shot(name: "sheet-group-agent") { model in
                model.groupProposals = []
                let saas = model.products.filter { $0.group == "SaaS Products" }
                let states: [GraphFreshness] = [.current, .stale, .missing]
                model.groupMembersOverride = saas.enumerated().map { index, product in
                    var checkout = LocalCheckout()
                    checkout.name = product.slug
                    checkout.path = "/Users/you/Developer/\(product.slug)"
                    var shown = product
                    shown.isDemo = false
                    return GroupMember(product: shown, checkout: index < states.count ? checkout : nil, graph: index < states.count ? states[index] : .missing)
                }
                model.sheet = .groupAgent("SaaS Products")
            },
        ]
        if let product = lumen {
            for tab in ProductTab.allCases {
                shots.append(Shot(name: "product-\(tab.rawValue.lowercased())") { $0.route = .product(product.id); $0.productTab = tab })
            }
            shots.append(Shot(name: "product-development-large-files") { model in
                model.route = .product(product.id)
                model.productTab = .development
                if let checkout = product.checkouts.first {
                    model.cache.git[checkout.id]?.largeFiles = LargeFiles(toolInstalled: true, total: 214, missing: 214)
                }
            })
            shots.append(Shot(name: "product-issues-selected") { model in
                model.route = .product(product.id)
                model.productTab = .issues
                model.selectedIssues = Set((product.issues ?? []).filter { !$0.isDone }.prefix(2).map(\.id))
                model.selectedGitHubIssues = Set(ProductIssues.githubIssues(product, cache: model.cache).prefix(1).map(\.id))
            })
            shots.append(Shot(name: "product-running-strip") { model in
                // A plan running while another tab is open: Work comes first, and the strip says what the agent is doing.
                guard var plan = (model.product(product.id)?.plans ?? []).first(where: { $0.phase == .ready || $0.phase == .executing }),
                      plan.steps.count >= 3 else { return }
                plan.phase = .executing
                plan.steps[0].doneAt = .now
                plan.steps[1].doneAt = .now
                model.updatePlan(plan.id, in: product.id) { $0 = plan }
                model.route = .product(product.id)
                model.productTab = .development
            })
            shots.append(Shot(name: "product-plans-executing") { model in
                // The ready demo plan, running: step 1 done, step 2 working, step 3's checkpoint unreadable.
                guard var plan = (model.product(product.id)?.plans ?? []).first(where: { $0.phase == .ready || $0.phase == .executing }),
                      plan.steps.count >= 3 else { return }
                plan.phase = .executing
                plan.steps[0].doneAt = .now
                plan.steps[0].summary = "Colors moved to CSS variables."
                // Its check passed: a small Checked mark in the row, not a line under it.
                var gate = TaskGate(run: UUID())
                gate.verify = .passed
                gate.verifySummary = "Run Tests passed"
                plan.steps[0].gate = gate
                model.update(product.id) { p in
                    if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = plan }
                }
                let working = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: plan.steps[1].id, run: UUID(),
                                                       status: .working, summary: "Adding the dark palette.", nextAction: "Check contrast")
                // Step 1 finished: Review is offered on it.
                let finished = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(plan), task: plan.steps[0].id, run: UUID(),
                                                        status: .completed, summary: "Colors moved to CSS variables.")
                model.planCheckpoints[product.id] = [.init(checkpoint: finished, written: .now, checkoutPath: ""),
                                                     .init(checkpoint: working, written: .now, checkoutPath: "")]
                model.planCheckpointProblems[product.id] = [.init(plan: plan.id, task: plan.steps[2].id,
                                                                   problem: "task-\(plan.steps[2].id).json is not in the checkpoint format: \"revision\" is missing.",
                                                                   written: .now)]
                // Step 2 runs in a terminal here, so it offers Pause.
                if let idle = TerminalLaunch.command(["/bin/sleep", "30"], kind: .agent, title: "Task: \(plan.steps[1].title)", in: NSTemporaryDirectory()) {
                    let session = model.terminals.open(idle, productID: product.id, checkoutID: nil)
                    model.taskRuns[session.id] = TaskRun(productID: product.id, planID: plan.id, stepID: plan.steps[1].id, program: "claude",
                                                         run: working.run, sessionID: session.id)
                    model.terminals.isVisible = false
                }
                model.route = .product(product.id)
                model.productTab = .plans
            } cleanup: { model in
                for (id, _) in model.taskRuns {
                    if let session = model.terminals.sessions.first(where: { $0.id == id }) { model.terminals.close(session) }
                }
                model.taskRuns = [:]
            })
            shots.append(Shot(name: "product-plans-checks") { model in
                // Two built tasks wait on the same check while the plan goes on to the third.
                guard var plan = (model.product(product.id)?.plans ?? []).first(where: { $0.phase == .ready || $0.phase == .executing }),
                      plan.steps.count >= 3 else { return }
                plan.phase = .executing
                for index in 0..<2 {
                    plan.steps[index].doneAt = .now
                    plan.steps[index].personCheck = .init(action: "Unlock the Mac and run tools/selftest.sh without touching the mouse or keyboard for two minutes. It passes when it ends with SELFTEST PASS.",
                                                          command: "tools/selftest.sh")
                }
                model.planCheckpoints[product.id] = []
                model.planCheckpointProblems[product.id] = []
                model.updatePlan(plan.id, in: product.id) { $0 = plan }
                model.route = .product(product.id)
                model.productTab = .plans
            })
            shots.append(Shot(name: "overview-essentials") { model in
                // An existing portfolio on a Mac without some of the tools skills call.
                model.essentialsMissingPreview = ["ffmpeg", "imagemagick", "pandoc", "poppler"]
                model.route = .overview
            })
            shots.append(Shot(name: "product-plans-audit") { model in
                model.planType = .security
                model.route = .product(product.id)
                model.productTab = .plans
            })
            shots.append(Shot(name: "product-plans-skills-first") { model in
                // A new project's kickoff plan, held back while the person picks skills.
                var plan = FeaturePlan(request: "# Subscription Desk kickoff\nBuild a subscription dashboard for small SaaS teams.")
                plan.waitingForSkills = true
                model.update(product.id) { $0.plans = [plan] }
                model.route = .product(product.id)
                model.productTab = .plans
            })
            shots.append(Shot(name: "product-issues-done") { model in
                IssuesTab.startsOnDone = true
                model.route = .product(product.id)
                model.productTab = .issues
                model.selectedIssues = []
                model.selectedGitHubIssues = []
            })
        }
        // A product with a short overview, so the Local Site card shows without scrolling
        if let site = model.products.first(where: { $0.slug == "ledgerly" && $0.primaryCheckout != nil }) ?? model.products.first(where: { $0.primaryCheckout != nil && $0.slug != "lumen" }) {
            shots.append(Shot(name: "product-overview-siteforge") { model in
                model.route = .product(site.id)
                model.productTab = .overview
                model.siteForgeInstalled = true
                let folder = site.primaryCheckout?.path ?? "/Users/demo/Projects/site"
                model.siteForgeSites = [SiteForgeSite(id: site.slug, name: site.name, url: "https://\(site.slug).localhost", status: "running",
                                                      stack: "node", codeFolder: folder, linked: folder)]
            })
            shots.append(Shot(name: "product-overview-siteforge-offer") { model in
                model.route = .product(site.id)
                model.productTab = .overview
                model.siteForgeInstalled = true
                model.siteForgeSites = []
            })
        }
        if let beacon = model.products.first(where: { $0.slug == "beacon" }) {
            shots.append(Shot(name: "product-install-links") { model in
                // A WordPress plugin linked into a Local site that is stopped. Real folders in the data folder, not demo
                // data, so the card shows what it shows for a real plugin.
                let base = model.store.location.directory.appending(path: "shot-wp")
                let plugin = base.appending(path: "code/beacon-forms"), plugins = base.appending(path: "Local Sites/beacon/app/public/wp-content/plugins")
                try? FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
                try? Data("<?php\n/*\n * Plugin Name: Beacon Forms\n * Version: 1.4.0\n */\n".utf8).write(to: plugin.appending(path: "beacon-forms.php"))
                try? FileManager.default.createSymbolicLink(atPath: plugins.appending(path: "beacon-forms").path, withDestinationPath: plugin.path)
                model.localSitesPreview = [LocalSite(id: "b1", name: "Beacon", path: base.appending(path: "Local Sites/beacon").path,
                                                     domain: "beacon.local", status: "halted")]
                model.update(beacon.id) { product in
                    product.isDemo = false
                    var checkout = LocalCheckout()
                    checkout.name = "beacon-forms"
                    checkout.path = plugin.path
                    product.checkouts = [checkout]
                    var link = InstallLink()
                    link.checkoutID = checkout.id
                    link.destinationFolder = plugins.path
                    link.linkName = "beacon-forms"
                    link.kind = .wordpressPlugin
                    link.siteName = "Beacon"
                    product.installLinks = [link]
                }
                model.route = .product(beacon.id)
                model.productTab = .development
            } cleanup: { model in
                model.update(beacon.id) { $0 = beacon }
            })
        }
        if let orbit = model.products.first(where: { $0.slug == "orbit-crm" }) {
            shots.append(Shot(name: "product-unknown-production") { $0.route = .product(orbit.id); $0.productTab = .development })
        }
        shots += [
            Shot(name: "deployments") { $0.route = .deployments },
            Shot(name: "leads") { $0.route = .leads },
            Shot(name: "infrastructure-health") { $0.route = .infrastructure; $0.infraTab = .health },
            Shot(name: "infrastructure-connections") { $0.route = .infrastructure; $0.infraTab = .connections },
            Shot(name: "git") { $0.route = .git },
            Shot(name: "terminals") { $0.route = .terminals },
            Shot(name: "product-overview-mcp") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }) { model.route = .product(lumen.id); model.productTab = .overview }
            },
            Shot(name: "toolbox") { model in
                // Skills are read from a folder inside the snapshot data, so the picture is the same on every Mac.
                model.agentHome = model.store.location.directory.appending(path: "snapshot-home")
                // The same apps count as installed on every Mac.
                model.installedAppsPreview = ["claude-desktop", "firefox", "vscode"]
                model.route = .toolbox
            },
            Shot(name: "sheet-skills") { model in
                model.agentHome = model.store.location.directory.appending(path: "snapshot-home")
                model.sheet = .skills(SkillPlan(repository: "anthropics/skills", commit: "9f2c41e0b7d3", folder: model.store.location.directory.appending(path: "none"), skills: [
                    FoundSkill(name: "frontend-design", summary: "Create distinctive, production-grade frontend interfaces that avoid generic AI aesthetics.", sources: ["skills/frontend-design"], recommended: true),
                    FoundSkill(name: "pdf", summary: "Read, fill, merge, and split PDF files.", sources: ["skills/pdf"], recommended: true),
                    FoundSkill(name: "skill-creator", summary: "Guide for creating and testing new skills.", sources: ["skills/skill-creator"], recommended: true),
                    FoundSkill(name: "template", summary: "A starting point for a new skill.", sources: ["template"], recommended: false),
                ]))
            },
            Shot(name: "sheet-skills-project") { model in
                // A suggested skill installed for one product: into its folder, not the home folder.
                model.agentHome = model.store.location.directory.appending(path: "snapshot-home")
                model.sheet = .skills(SkillPlan(repository: "anthropics/skills", commit: "9f2c41e0b7d3", folder: model.store.location.directory.appending(path: "none"), skills: [
                    FoundSkill(name: "frontend-design", summary: "Create distinctive, production-grade frontend interfaces that avoid generic AI aesthetics.", sources: ["skills/frontend-design"], recommended: true),
                ], preselect: ["frontend-design"], projectFolder: model.store.location.directory.appending(path: "snapshot-project"), projectName: "Lumen"))
            },
            Shot(name: "sheet-release-channel") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }) { model.sheet = .releaseChannel(lumen.id) }
            },
            Shot(name: "sheet-keys-export") { model in
                // Two real (not demo) Keychain secrets, like the Leads companion token, to seal into a keys file.
                for key in ["FORGEDECK_COMPANION_TOKEN", "STRIPE_SECRET_KEY"] where !model.portfolio.variables.contains(where: { $0.key == key }) {
                    var draft = VariableDraft()
                    draft.key = key
                    draft.value = "shot-value"
                    _ = model.saveVariable(draft)
                }
                model.route = .secrets
                model.sheet = .keys(.export)
            },
            Shot(name: "sheet-keys-import") { model in
                let url = model.store.location.directory.appending(path: "From Studio Mac.\(KeyBundle.fileExtension)")
                if !FileManager.default.fileExists(atPath: url.path) {
                    let items = ["FORGEDECK_COMPANION_TOKEN", "STRIPE_SECRET_KEY", "POSTHOG_KEY"].map { key in
                        var variable = VariableDefinition()
                        variable.key = key
                        variable.isSecret = true
                        variable.credential = .keychain()
                        return KeyBundle.Item(variable: variable, value: "shot-value")
                    }
                    try? KeyBundle.seal(items, passphrase: "harbor velvet quartz ninety", rounds: 20_000).write(to: url)
                }
                model.route = .secrets
                model.sheet = .keys(.importFile(url))
            },
            Shot(name: "sheet-env-proposals") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }) { model.sheet = .environmentProposals(lumen.id) }
            },
            Shot(name: "sheet-run-setup") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }) { model.sheet = .runSetup(lumen.id) }
            },
            Shot(name: "sheet-leads-setup") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }) { model.sheet = .leadsSetup(lumen.id) }
            },
            Shot(name: "sheet-probe") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }), let production = lumen.environments.first(where: { $0.tier == .production }) {
                    model.sheet = .probe(productID: lumen.id, environmentID: production.id)
                }
            },
            Shot(name: "sheet-profile-draft") { model in
                if let lumen = model.products.first(where: { $0.slug == "lumen" }), let local = lumen.environment(tier: .development) {
                    var draft = AgentProfileDraft.make(product: lumen, environment: local, portfolio: model.portfolio)
                    draft.allowedExecutables = ["node", "pnpm"] // the demo checkout has no files on this Mac
                    model.sheet = .profileDraft(productID: lumen.id, draft)
                }
            },
            Shot(name: "secrets") { $0.route = .secrets },
            Shot(name: "secrets-shared") { model in
                // Definitions only: no Keychain item is written for a screenshot.
                for (index, key) in ["ANTHROPIC_API_KEY", "DATABASE_URL", "OPENAI_API_KEY"].enumerated()
                where !model.portfolio.variables.contains(where: { $0.key == key && $0.allowedTiers.count == 3 }) {
                    var variable = VariableDefinition()
                    variable.key = key
                    variable.isSecret = true
                    variable.credential = CredentialReference.keychain()
                    variable.scope = index == 1 ? .product(lumen?.id ?? UUID()) : .global
                    variable.allowedTiers = [.development, .staging, .production]
                    variable.sharedWithProduction = index == 2 ? true : nil
                    model.portfolio.variables.append(variable)
                }
                model.route = .secrets
            },
            Shot(name: "activity") { $0.route = .activity },
            Shot(name: "production-context") { $0.route = .overview; $0.context = .production },
            Shot(name: "palette") { $0.context = .staging; $0.route = .overview; $0.paletteOpen = true },
            Shot(name: "sheet-add-product") { $0.paletteOpen = false; $0.sheet = .addProduct },
            Shot(name: "sheet-add-product-github") { model in
                AddProductState.shared.initialMode = .github
                AddProductState.shared.initialRepository = "acme/subscription-desk"
                model.paletteOpen = false
                // The previous shot shows the same sheet: close it so this one opens fresh on the GitHub tab.
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .addProduct }
            },
            Shot(name: "sheet-add-product-theme") { model in
                // A WordPress theme with tools inside: one product, the folders inside as its parts.
                let theme = FileManager.default.temporaryDirectory.appending(path: "forgedeck-snapshot/agentpress", directoryHint: .isDirectory)
                let files = ["style.css": "/*\nTheme Name: AgentPress\n*/\n", "Showcase/ayvo-promo/package.json": "{}",
                             "_agentpress/browser/package.json": "{}", "_agentpress/client/requirements.txt": "requests\n"]
                for (name, text) in files {
                    let url = theme.appending(path: name)
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? text.write(to: url, atomically: true, encoding: .utf8)
                }
                AddProductState.shared.pendingFolders = [theme]
                model.paletteOpen = false
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .addProduct }
            },
            Shot(name: "sheet-new-project") { $0.paletteOpen = false; NewProjectSheet.preset = nil; $0.sheet = .newProject },
            Shot(name: "sheet-new-project-filled") { model in
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetAttachments = [
                    .init(path: "/tmp/Subscription Desk spec.pdf", bytes: 1_840_000, isFolder: false),
                    .init(path: "/tmp/mockups", bytes: 6_200_000, isFolder: true),
                ]
                model.sheet = .newProject
            },
            Shot(name: "sheet-new-project-starter") { NewProjectSheet.preset = .starter; NewProjectSheet.presetAttachments = []; $0.sheet = .newProject },
            Shot(name: "sheet-new-project-kickoff") { NewProjectSheet.preset = .agent; NewProjectSheet.presetKickoff = true; $0.sheet = .newProject },
            Shot(name: "sheet-new-project-kit") { model in
                NewProjectSheet.presetKickoff = false
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetKit = "roblox-game"
                // The previous shot shows the same sheet: close it so this one opens fresh on the kit.
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .newProject }
            },
            Shot(name: "sheet-new-project-kit-mismatch") { model in
                // A Roblox idea with the Unity kit picked: the sheet offers to switch.
                NewProjectSheet.presetKickoff = false
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetKit = "unity-game"
                NewProjectSheet.presetIdea = "Read through and create Wild Islands for Roblox: collect creatures and build your island."
                NewProjectSheet.presetCategory = .games
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .newProject }
            },
            Shot(name: "sheet-new-project-kit-learning") { model in
                // Game-Anything's learning game, among the game kits.
                NewProjectSheet.presetIdea = "Teach slope-intercept form and parabolas to grades 7 to 10."
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetKit = "game-anything"
                NewProjectSheet.presetCategory = .games
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .newProject }
            },
            Shot(name: "sheet-new-project-kit-web") { model in
                NewProjectSheet.presetIdea = nil
                // A website kit, with a design skill chosen.
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetKit = "saas"
                NewProjectSheet.presetDesign = "hallmark"
                NewProjectSheet.presetCategory = .web
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .newProject }
            },
            Shot(name: "sheet-new-project-kit-blood") { model in
                // A language kit among the apps.
                NewProjectSheet.presetIdea = "A log search tool that finds error bursts in large server logs faster than grep."
                NewProjectSheet.preset = .agent
                NewProjectSheet.presetKit = "blood-app"
                NewProjectSheet.presetDesign = nil
                NewProjectSheet.presetCategory = .apps
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .newProject }
            },
            Shot(name: "product-setup") { model in
                guard let orbit = model.products.first(where: { $0.slug == "orbit-crm" }) else { return }
                model.update(orbit.id) { $0.genesis = DemoFixtures.genesis() }
                model.route = .product(orbit.id)
                model.productTab = .overview
            },
            Shot(name: "sheet-plan") { model in
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      let plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                model.route = .product(lumen.id)
                model.productTab = .issues
                model.sheet = .plan(productID: lumen.id, planID: plan.id)
            },
            Shot(name: "sheet-new-plan") { model in
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }) else { return }
                model.route = .product(lumen.id)
                model.productTab = .plans
                model.planType = nil
                model.sheet = .newPlan(lumen.id)
            },
            Shot(name: "sheet-plan-critique") { model in
                // A plan under review with the experience critic's findings: one used, two open.
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      var plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                var critique = PlanCritique(status: .done, critic: "codex", lens: .webApp, focuses: [.experience, .security])
                critique.summary = "The theme work is thorough, but people never see a theme before it is applied, and the switch is hard to find."
                let second = plan.steps.dropFirst().first?.id
                critique.findings = [
                    .init(severity: "important", title: "Preview a theme before applying it",
                          detail: "People pick a palette blind; show the page in the theme on hover or focus.", focus: .experience,
                          change: .add, after: second, newTitle: "Preview the theme on hover and focus",
                          newDetail: "The embed shows the page in a theme before it is applied. Check: hovering Dark previews it; leaving restores the current one."),
                    .init(severity: "important", title: "Escape the data-theme attribute",
                          detail: "The embed reads it from the host page; only light, dark, and auto may reach the stylesheet.", step: plan.steps.dropFirst(2).first?.id,
                          focus: .security, change: .edit, newDetail: "Read the attribute on mount and accept only light, dark, or auto; anything else falls back to auto. Check with a hostile value."),
                    .init(severity: "minor", title: "Drop the optional switcher", detail: "The host page already picks the theme; a second control confuses people.",
                          step: plan.steps.dropFirst(3).first?.id, focus: .experience, change: .remove),
                    .init(severity: "minor", title: "Announce the change to screen readers", detail: "Say the new theme's name when it switches.",
                          step: plan.steps.first?.id, focus: .experience, change: .note),
                ]
                critique.findings?[3].used = true
                plan.critique = critique
                model.update(lumen.id) { p in
                    if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = plan }
                }
                model.route = .product(lumen.id)
                model.productTab = .plans
                model.sheet = .plan(productID: lumen.id, planID: plan.id)
            },
            Shot(name: "sheet-plan-review") { model in
                // A plan nobody has reviewed yet: pick the reviews and the agent, then Review Plan.
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      let plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                model.update(lumen.id) { p in
                    if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i].critique = nil }
                }
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .plan(productID: lumen.id, planID: plan.id) }
            },
            Shot(name: "sheet-plan-critique-running") { model in
                // A critique under way: when it started, and Stop.
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      var plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                plan.critique = PlanCritique(status: .running, critic: "agy", lens: .plugin, started: model.now.addingTimeInterval(-180), focuses: [.security, .experience])
                model.update(lumen.id) { p in
                    if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = plan }
                }
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .plan(productID: lumen.id, planID: plan.id) }
            },
            Shot(name: "sheet-plan-agent-changes") { model in
                // A running plan where task 1's agent added a task after it and changed task 3 (once: the shot runs in both modes).
                model.planType = nil
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      var plan = lumen.plans?.first(where: { $0.phase == .ready || $0.steps.contains { $0.addedByTask != nil } }),
                      plan.steps.count >= 3 else { return }
                if !plan.steps.contains(where: { $0.addedByTask != nil }) {
                    plan.phase = .executing
                    plan.steps[0].doneAt = .now
                    plan.steps[0].summary = "Colors moved to CSS variables."
                    var added = FeaturePlan.Step(id: "1a", title: "Move the chart colors to the same variables",
                                                 detail: "Task 1 found the charts keep their own palette. Acceptance: charts follow the theme.")
                    added.addedByTask = plan.steps[0].id
                    plan.steps.insert(added, at: 1)
                    plan.steps[3].editedByTask = plan.steps[0].id
                    model.update(lumen.id) { p in
                        if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = plan }
                    }
                }
                model.sheet = nil
                DispatchQueue.main.async { model.sheet = .plan(productID: lumen.id, planID: plan.id) }
            },
            Shot(name: "sheet-plan-added-step") { model in
                // A plan under review with a step the person added (once: the shot runs in both modes).
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      let plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                if !plan.steps.contains(where: { $0.added == true }),
                   case .success(let edited) = FeaturePlans.addStep(to: plan, title: "Document the theme options",
                                                                    detail: "A docs page for data-theme.", after: plan.steps.first?.id) {
                    model.update(lumen.id) { p in
                        if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = edited }
                    }
                }
                model.route = .product(lumen.id)
                model.productTab = .plans
                model.sheet = .plan(productID: lumen.id, planID: plan.id)
            },
            Shot(name: "sheet-plan-executing") { model in
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      var plan = lumen.plans?.first(where: { $0.phase == .ready }) else { return }
                plan.phase = .executing
                plan.steps[0].doneAt = .now
                model.update(lumen.id) { p in
                    if let i = p.plans?.firstIndex(where: { $0.id == plan.id }) { p.plans![i] = plan }
                }
                model.route = .product(lumen.id)
                model.productTab = .plans
                model.sheet = .plan(productID: lumen.id, planID: plan.id)
            },
            Shot(name: "sheet-plan-done") { model in
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }),
                      let plan = lumen.plans?.first(where: { $0.phase == .done }) else { return }
                model.route = .product(lumen.id)
                model.productTab = .issues
                model.sheet = .plan(productID: lumen.id, planID: plan.id)
            },
            Shot(name: "sheet-blueprint") { model in
                guard let orbit = model.products.first(where: { $0.slug == "orbit-crm" }) else { return }
                model.update(orbit.id) { $0.genesis = DemoFixtures.genesis() }
                model.route = .product(orbit.id)
                model.sheet = .blueprint(orbit.id)
            },
            Shot(name: "product-setup-building") { model in
                guard let orbit = model.products.first(where: { $0.slug == "orbit-crm" }) else { return }
                var genesis = DemoFixtures.genesis()
                genesis.approvedStack = "Next.js + PostgreSQL + Stripe"
                genesis.phase = .building
                genesis.plannedProduction = "Vercel, app.subscriptiondesk.example, with staging"
                // The build runs as a plan: two tasks done, the third next.
                var plan = FeaturePlan(request: "# Build Orbit CRM")
                plan.title = "Build Orbit CRM"
                plan.phase = .executing
                plan.steps = [FeaturePlan.Step(id: "1", title: "Generate the app with create-next-app"),
                              FeaturePlan.Step(id: "2", title: "Add Prisma with the accounts and plans schema"),
                              FeaturePlan.Step(id: "3", title: "Sign-in and the accounts dashboard"),
                              FeaturePlan.Step(id: "4", title: "Stripe checkout and webhooks"),
                              FeaturePlan.Step(id: "5", title: "Version and health routes, run.json, and a passing build")]
                plan.steps[0].doneAt = .now
                plan.steps[0].summary = "Next.js 16 app router, TypeScript; npm run build passes."
                plan.steps[1].doneAt = .now
                plan.steps[1].summary = "Schema and first migration; 6 tests pass."
                genesis.buildPlan = plan.id
                model.update(orbit.id) { $0.genesis = genesis; $0.plans = ($0.plans ?? []) + [plan] }
                model.route = .product(orbit.id)
                model.productTab = .overview
            },
            Shot(name: "sheet-variable") { $0.sheet = .variable(VariableDraft()) },
            Shot(name: "sheet-secret-fields") { model in
                var draft = VariableDraft()
                draft.key = "AWS"
                draft.multi = true
                if let lumen { draft.scope = .product(lumen.id) }
                draft.fields = [SecretFieldDraft(key: "AWS_ACCESS_KEY_ID", value: "x"), SecretFieldDraft(key: "AWS_SECRET_ACCESS_KEY", value: "y")]
                model.sheet = .variable(draft)
            },
            Shot(name: "sheet-secret-shared") { model in
                var draft = VariableDraft()
                draft.key = "VERCEL_TOKEN"
                draft.scope = .global
                draft.sharedWith = Set(model.products.prefix(3).map(\.id))
                model.sheet = .variable(draft)
            },
            Shot(name: "sheet-confirm") {
                $0.sheet = .confirm(ConfirmRequest(title: "Run \"Migrate database\"", message: "Production critical action for Lumen in Production.",
                                                   checks: [.init(label: "Target", meta: "this Mac", ok: true), .init(label: "Command", meta: "npm run migrate", ok: true),
                                                            .init(label: "Variables", meta: "DATABASE_URL", ok: false)],
                                                   footnote: "This is written to the audit log.", isProduction: true, confirmLabel: "Hold to Run", requiresHold: true) {})
            },
            Shot(name: "sheet-confirm-local") {
                $0.sheet = .confirm(ConfirmRequest(title: "Update the graph (code only)?", message: "graphify will write in lumen. Writes graphify-out/ in the repository.",
                                                   checks: [.init(label: "Folder", meta: "~/code/lumen", ok: true)], confirmLabel: "Run") {})
            },
            Shot(name: "sheet-rename-group") { $0.sheet = .rename(.group("SaaS Products")) },
            Shot(name: "sheet-rename-product") { model in
                if let product = model.products.first { model.sheet = .rename(.product(product.id)) }
            },
            Shot(name: "sheet-remove-product") { model in
                if let product = model.products.first { model.confirmRemove(product) }
            },
            Shot(name: "toast") { $0.sheet = nil; $0.show("Opened lumen in Terminal") },
            // Needs a real GitHub product in the data folder; skipped with demo data.
            Shot(name: "sheet-ci", wait: 12) { model in
                model.toast = nil
                if let product = model.products.first(where: { !$0.isDemo && model.ciRepository($0) != nil }) {
                    model.sheet = .ciFailure(productID: product.id, runID: nil)
                }
            },
            Shot(name: "usage-panel", wait: 1.2) { model in
                model.toast = nil
                model.route = .overview
                model.usagePanelVisible = true
                model.refreshUsage()
            },
            Shot(name: "usage-panel-open", wait: 1.2) { model in
                model.usagePanelVisible = true
                model.usageExpanded = ["Claude Code", GrokLimitCheck.toolName]
            },
            Shot(name: "terminal-dock") { model in
                model.usageExpanded = []
                model.usagePanelVisible = false
                model.toast = nil
                model.route = .overview
                guard model.terminals.sessions.isEmpty else { return }
                let folder = model.store.location.directory.path
                // A fixed, harmless script, so the picture is the same on every Mac.
                let script = "print -P '%F{green}~/code/lumen%f on %F{magenta}main%f'; print 'npm run dev'; print; print '  ▲ Next.js 15 ready on http://localhost:3000'; print '  ✓ Compiled /dashboard in 412 ms'; sleep 600"
                if let launch = TerminalLaunch.command(["/bin/zsh", "-f", "-c", script], kind: .recipe, title: "Start Dev Server", in: folder),
                   let lumen = model.products.first(where: { $0.slug == "lumen" }) {
                    model.terminals.open(launch, productID: lumen.id, checkoutID: lumen.primaryCheckout?.id)
                }
                if var shell = TerminalLaunch.command(["/bin/zsh", "-f"], kind: .shell, title: "Beacon", in: folder),
                   let beacon = model.products.first(where: { $0.slug == "beacon" }) {
                    // A neutral prompt: the default one shows this Mac's name, which does not belong in published pictures.
                    shell.environment.append("PS1=~/code/beacon %# ")
                    // The header an agent with linked context gets, so the snapshot shows it.
                    shell.banner = AgentContextBundle(contextFile: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/ForgeDeck/context/beacon/CONTEXT.md"),
                                                      workingDirectory: folder, readableFolders: ["/code/lumen"], relatedNames: ["Lumen"], approxTokens: 2_400, contextFolders: ["/ctx"])
                        .banner(product: "Beacon", program: "claude")
                    model.terminals.open(shell, productID: beacon.id, checkoutID: nil)
                }
                if let first = model.terminals.sessions.first { model.terminals.selectedID = first.id }
            },
            // On Beacon's page the dock shows only Beacon's shell; Lumen's dev server is under All Terminals.
            Shot(name: "terminal-dock-product") { model in
                model.toast = nil
                if let beacon = model.products.first(where: { $0.slug == "beacon" }) { model.route = .product(beacon.id) }
                model.terminals.isVisible = true
            },
            // A product with no terminal of its own: the dock says so instead of showing another product's.
            Shot(name: "terminal-dock-empty") { model in
                model.toast = nil
                if let other = model.products.first(where: { $0.slug != "beacon" && $0.slug != "lumen" }) { model.route = .product(other.id) }
                model.terminals.isVisible = true
            },
            // Skills were installed while an agent ran in Lumen: the Skills card offers Restart Agent.
            Shot(name: "product-skills-restart") { model in
                model.toast = nil
                guard let lumen = model.products.first(where: { $0.slug == "lumen" }) else { return }
                if let launch = TerminalLaunch.command(["/bin/zsh", "-f", "-c", "print 'Suggest Skills · Lumen'; sleep 600"], kind: .agent, title: "Suggest Skills · Lumen",
                                                       in: model.store.location.directory.path) {
                    model.terminals.open(launch, productID: lumen.id, checkoutID: lumen.primaryCheckout?.id)
                }
                model.skillsChangedAt[lumen.id] = .distantFuture
                model.terminals.isVisible = false
                model.route = .product(lumen.id)
                model.productTab = .development
            },
        ]
        return shots
    }

    static func seed(_ model: AppModel) {
        guard Runtime.environment["APP_SEED"] == "demo", model.products.isEmpty else { return }
        DemoFixtures.install(count: 8, into: &model.portfolio, cache: &model.cache)
        // Variables, a recipe, and a profile, so those screens show their populated state.
        guard let lumen = model.portfolio.products.firstIndex(where: { $0.slug == "lumen" }) else { return }
        let product = model.portfolio.products[lumen]
        func variable(_ key: String, _ scope: VariableScope, secret: Bool, tiers: [EnvironmentTier], value: String = "", rotation: Int? = nil) {
            var definition = VariableDefinition()
            definition.key = key
            definition.scope = scope
            definition.isSecret = secret
            definition.allowedTiers = tiers
            if secret {
                var reference = CredentialReference.keychain()
                reference.rotationIntervalDays = rotation
                reference.createdAt = Date.now.addingTimeInterval(-86_400 * 80)
                definition.credential = reference
                try? model.keychain.write("demo-value-not-a-real-secret", locator: reference.locator)
            } else {
                definition.plainValue = value
            }
            model.portfolio.variables.append(definition)
        }
        let development = product.environment(tier: .development)!, production = product.environment(tier: .production)!
        variable("LOG_LEVEL", .global, secret: false, tiers: [.development, .staging, .production], value: "info")
        variable("LOG_LEVEL", .environment(product: product.id, environment: development.id), secret: false, tiers: [.development], value: "debug")
        variable("DATABASE_URL", .environment(product: product.id, environment: development.id), secret: true, tiers: [.development])
        variable("DATABASE_URL", .environment(product: product.id, environment: production.id), secret: true, tiers: [.production], rotation: 90)
        variable("STRIPE_SECRET_KEY", .environment(product: product.id, environment: production.id), secret: true, tiers: [.production], rotation: 30)
        variable("POSTHOG_KEY", .product(product.id), secret: true, tiers: [.development, .staging])
        var recipe = ActionRecipe()
        recipe.label = "Run Tests"
        recipe.executable = "pnpm"
        recipe.arguments = ["test"]
        recipe.checkoutID = product.primaryCheckout?.id
        recipe.environmentID = development.id
        recipe.safety = .localWrite
        recipe.isApproved = true
        var suggested = ActionRecipe()
        suggested.label = "Start Dev Server"
        suggested.executable = "pnpm"
        suggested.arguments = ["run", "dev"]
        suggested.environmentID = development.id
        suggested.safety = .localWrite
        suggested.isSuggested = true
        suggested.opensInTerminal = true
        var migrate = ActionRecipe()
        migrate.label = "Migrate database"
        migrate.executable = "pnpm"
        migrate.arguments = ["run", "migrate"]
        migrate.environmentID = production.id
        migrate.variableKeys = ["DATABASE_URL"]
        migrate.safety = .productionCritical
        migrate.isApproved = true
        if let beacon = model.portfolio.products.first(where: { $0.slug == "beacon" }),
           let parcelwise = model.portfolio.products.first(where: { $0.slug == "parcelwise" }) {
            model.portfolio.products[lumen].contextLinks = [ContextLink(productID: beacon.id, includePack: true, note: "Shares the status API"),
                                                            ContextLink(productID: parcelwise.id)]
        }
        var profile = TerminalProfile()
        profile.name = "tests"
        profile.environmentID = development.id
        profile.allowedExecutables = ["pnpm", "node"]
        profile.variableAllowlist = ["DATABASE_URL", "LOG_LEVEL"]
        var mobile = ActionRecipe()
        mobile.label = "Build and Run on iPhone 17 Pro Simulator"
        mobile.setSteps([["npm", "run", "build:app"], ["npx", "cap", "run", "ios", "--target", "2F36B191-186F-4F24-8FE5-D91A35997D87", "--no-sync"]])
        mobile.environmentID = development.id
        mobile.safety = .localWrite
        mobile.isSuggested = true
        mobile.opensInTerminal = true
        model.portfolio.products[lumen].recipes = [recipe, suggested, mobile, migrate]
        model.portfolio.products[lumen].profiles = [profile]
    }

    static func runIfRequested(model: AppModel, openSettings: OpenSettingsAction) {
        let env = Runtime.environment
        guard let dir = env["APP_SNAPSHOT"], !dir.isEmpty else { return }
        guard StoreLocation.isOverridden() else {
            print("SNAPSHOT refused: set FORGEDECK_HOME to a temporary folder")
            NSApp.terminate(nil)
            return
        }
        seed(model)
        let only = env["APP_SNAPSHOT_PAGES"].map { Set($0.split(separator: ",").map(String.init)) }
        Task {
            var activity: IOPMAssertionID = 0
            IOPMAssertionDeclareUserActivity("Snapshots" as CFString, kIOPMUserActiveLocal, &activity)
            var awake: IOPMAssertionID = 0
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "Snapshots" as CFString, &awake)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? await Task.sleep(for: .seconds(1.2))
            if let size = env["APP_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
               let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.setContentSize(NSSize(width: size[0], height: size[1]))
                try? await Task.sleep(for: .seconds(0.5))
            }
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                model.context = .staging
                model.sheet = nil
                model.paletteOpen = false
                for shot in shots(model) where only?.contains(shot.name) ?? true {
                    // A shot opens its own overlay; one left from an earlier shot would cover it.
                    if only != nil {
                        model.sheet = nil
                        model.paletteOpen = false
                        model.usagePanelVisible = false
                        model.toast = nil
                    }
                    model.essentialsMissingPreview = nil
                    model.localSitesPreview = nil
                    model.installedAppsPreview = nil
                    shot.prepare(model)
                    try? await Task.sleep(for: .seconds(shot.wait))
                    capture(to: "\(dir)/\(shot.name)-\(mode).png")
                    shot.cleanup?(model)
                }
                model.sheet = nil
                model.paletteOpen = false
                model.toast = nil
                model.terminals.terminateAll()
                model.terminals.sessions = []
                model.terminals.isVisible = false
            }
            if only == nil || only?.contains("notes-panel") == true, let lumen = model.products.first(where: { $0.slug == "lumen" }) ?? model.products.first {
                model.notesProductID = lumen.id
                model.notesAdded = [
                    NoteEntry(issueID: UUID(), productID: lumen.id, title: "Save button overlaps the footer at 1050 wide", at: .now.addingTimeInterval(-60)),
                    NoteEntry(issueID: UUID(), productID: lumen.id, title: "Search keeps the old query after clearing", at: .now.addingTimeInterval(-420)),
                ]
                NotesPanelController.shared.show(model: model)
                for mode in ["light", "dark"] {
                    NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                    try? await Task.sleep(for: .seconds(0.7))
                    capture(to: "\(dir)/notes-panel-\(mode).png", window: NotesPanelController.shared.window)
                }
                NotesPanelController.shared.hide()
            }
            if only == nil || only?.contains("settings") == true {
                // Remote Mac: the host side with a code showing and one paired Mac; this Mac not paired yet.
                model.sheet = nil
                model.portfolio.settings.remoteHost = nil
                model.missingAgentsPreview = ["claude", "codex", "opencode"]
                model.pairingCode = RemotePairing.makeCode()
                model.remoteSetup = RemoteSetupStatus(remoteLoginOn: true, hostFingerprint: "SHA256:q3Vt9xR2mWb7LkP0dFh4sNc8yZu1aEoJ6gTi5vXwBnM",
                                                      publicKey: NSHomeDirectory() + "/.ssh/id_ed25519.pub", keyChecked: true, hostKeyKnown: false)
                model.portfolio.settings.pairedMacs = [PairedMac(id: UUID(), name: "MacBook Pro", tokenHash: RemotePairing.hash(RemotePairing.makeToken()),
                                                                 pairedAt: .now.addingTimeInterval(-86_400))]
                let main = NSApp.windows.first { $0.canBecomeMain && !$0.isSheet }
                openSettings()
                try? await Task.sleep(for: .seconds(1))
                for mode in ["light", "dark"] {
                    NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                    for tab in SettingsTab.allCases {
                        SettingsState.shared.tab = tab
                        try? await Task.sleep(for: .seconds(0.7))
                        let settings = NSApp.windows.first { $0.isVisible && $0 !== main && $0.identifier?.rawValue.contains("Settings") == true }
                            ?? NSApp.windows.first { $0.isVisible && $0 !== main && $0.canBecomeKey && $0.title == tab.title }
                        capture(to: "\(dir)/settings-\(tab.rawValue)-\(mode).png", window: settings)
                    }
                }
            }
            print("SNAPSHOT done \(dir)")
            NSApp.terminate(nil)
        }
    }

    private static func capture(to path: String, window: NSWindow? = nil) {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        guard let window = window ?? NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) else {
            print("SNAPSHOT no window")
            return
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        let size = window.contentView?.bounds.size ?? .zero
        GridProbes.shared.write(to: path.replacingOccurrences(of: ".png", with: "-layout.json"), window: size)
        try? FileManager.default.removeItem(atPath: path)
        for _ in 1...3 {
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
            try? shot.run()
            shot.waitUntilExit()
            if FileManager.default.fileExists(atPath: path) {
                print("SNAPSHOT \(path)")
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("SNAPSHOT \(path) (fallback: no Screen Recording permission, materials are blank)")
        }
    }
}
