import AppKit
import ForgeDeckKit
import SwiftUI

// New Project: from an idea to a registered, agent-ready product. ForgeDeck makes the folder, the Git repository, and
// the product record; a starter's generator runs from a fixed argument list in a terminal; the agent plans in
// .forgedeck/blueprint.json and builds only after the person approves the plan here.

extension AppModel {
    /// The blueprint to show: the file the agent wrote, or a labeled fixture for a demo product.
    func blueprint(_ product: Product) -> BlueprintFile? {
        product.isDemo ? DemoFixtures.blueprint(for: product) : blueprintFiles[product.id]
    }

    /// Where new projects go unless the person picks another folder: the last one used, or a usual code folder.
    var defaultProjectParent: String {
        if let saved = UserDefaults.standard.string(forKey: "genesis.parent"), FileManager.default.fileExists(atPath: saved) { return saved }
        let home = NSHomeDirectory()
        for name in ["Developer", "Projects", "Code", "code", "src", "dev"] {
            let path = (home as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return path }
        }
        return home
    }

    /// The agent session running in the product's folder in a built-in terminal.
    func agentSession(_ product: Product) -> TerminalSession? {
        terminals.sessions(for: product.id).last { $0.launch.kind == .agent }
    }

    /// True while an agent works for the product here or in an external terminal that ForgeDeck still watches.
    func isAgentWorking(_ product: Product) -> Bool {
        agentSession(product) != nil || agentFileWatches[product.id] != nil
    }

    func genesisChecklist(_ product: Product) -> GenesisChecklist {
        var inputs = GenesisChecklist.Inputs()
        inputs.agentName = AgentCatalog.name(portfolio.agentProgram(for: product))
        inputs.blueprint = blueprint(product)
        inputs.agentRunning = product.isDemo || isAgentWorking(product)
        inputs.scaffoldRunning = genesisScaffolds[product.id]?.isRunning == true
        inputs.runToReview = runProposals(product).filter(\.isAddable).count
        inputs.environmentsToReview = environmentProposals(product).filter(\.isAddable).count
        inputs.skillsToReview = skillsToReview(product).count
        return GenesisChecklist.make(product, inputs: inputs)
    }

    // MARK: Creating

    /// Makes the folder and the product, then starts the starter's generator or the agent's planning.
    func createProject(_ request: GenesisRequest) async -> String? {
        let creation: GenesisCreation
        do {
            creation = try await ProjectGenesis.create(request, existing: portfolio.products, runner: SystemProcessRunner())
        } catch {
            return String(describing: error)
        }
        // Checked again after the await: another window or the CLI may have added the folder meanwhile.
        if let owner = portfolio.products.first(where: { $0.checkouts.contains { $0.path == creation.path } }) {
            return "\(abbreviate(creation.path)) already belongs to \(owner.name)."
        }
        let product = ProjectGenesis.product(for: request, creation: creation, existing: portfolio.products)
        portfolio.products.append(product)
        save()
        UserDefaults.standard.set(request.parent, forKey: "genesis.parent")
        record("product.create", product: product,
               detail: "kind=new-project attachments=\(request.attachmentsToCopy.count) starter=\(request.starter?.id ?? "agent")\(request.kickoffPrompt != nil && request.kit != nil ? " kit=\(request.kit!.id)" : "") git=\(creation.gitInitialized) folder=\(creation.createdFolder ? "new" : "existing")")
        sheet = nil
        open(product)
        for note in creation.notes { show(note, isError: true) }
        if var kickoff = request.kickoffPrompt {
            // Attached files go in the brief, so planning, the skills suggestion, and every task can find them.
            if let attached = ProjectAttachments.promptSection(ProjectAttachments.list(in: creation.path)) { kickoff += "\n\n" + attached }
            // The prompt becomes a feature plan: the agent writes tasks, the person reviews them under Plans.
            if request.skillsFirst { planAfterSkills(kickoff, in: product, kit: request.kit) } else { planFeature(kickoff, in: product) }
        } else if let starter = request.starter {
            if starter.needsEmptyFolder {
                runStarter(product)
            } else {
                ProjectGenesis.writeRunFile(for: starter, in: creation.path)
                show("Created \(product.name) in \(abbreviate(creation.path))")
            }
        } else {
            startGenesisPlan(product)
        }
        Task { await refresh(product, announce: false) }
        return nil
    }

    /// Starts the agent on the plan: research, write the blueprint, then wait for approval.
    func startGenesisPlan(_ product: Product) {
        guard let checkout = checkout(for: product) else { return }
        Task {
            let tools = await Task.detached { ProjectGenesis.installedTools() }.value
            if pluginRows == nil { await loadInstalledPlugins() }
            let prompt = GenesisPrompt.plan(product, folder: checkout.path, tools: tools, cli: cliCommand,
                                            installedSkills: Array(installedSkills(for: product)), installedPlugins: installedPlugins(for: product))
            startSetupAgent(product, checkout: checkout, prompt: prompt, title: "Plan", audit: "genesis.plan")
        }
    }

    /// Runs the starter's generator in a terminal the person can see and answer. Its exit code is kept on the product.
    func runStarter(_ product: Product) {
        guard let checkout = checkout(for: product), let starter = GenesisStarter.find(product.genesis?.starter) else { return }
        let commands = starter.scaffoldCommands(slug: product.slug, module: ProjectGenesis.moduleName(for: product.name))
        var resolved: [[String]] = []
        for step in commands {
            guard let name = step.first, let program = ExecutableLocator.find(name) else {
                return show("\(step.first ?? "A program") is not installed, so the \(starter.title) generator can't run.", isError: true)
            }
            resolved.append([program.path] + step.dropFirst())
        }
        update(product.id) { $0.genesis?.scaffoldExit = nil; $0.genesis?.phase = .building }
        record("genesis.scaffold", product: product, detail: "starter=\(starter.id)")
        if terminalsInApp {
            do {
                let script = try launcher.writeScript(commands: resolved, in: checkout.path)
                guard var launch = TerminalLaunch.command(["/bin/zsh", script.path], kind: .recipe, title: "\(starter.title) generator", in: checkout.path) else {
                    return show("The terminal could not start.", isError: true)
                }
                launch.banner = "\(Brand.name) runs the \(starter.title) generator in \(abbreviate(checkout.path)):\r\n"
                    + commands.map { "  $ " + $0.joined(separator: " ") }.joined(separator: "\r\n") + "\r\n"
                let session = terminals.open(launch, productID: product.id, checkoutID: checkout.id)
                genesisScaffolds[product.id] = session
                session.onExit = { [weak self] session in
                    guard let self else { return }
                    var code: Int32 = 1
                    if case .exited(let exit) = session.state { code = exit ?? 1 }
                    self.finishScaffold(product.id, exit: code)
                }
            } catch {
                show("Could not prepare the generator: \(error.localizedDescription)", isError: true)
            }
            return
        }
        Task {
            let outcome = await launcher.run(commands: resolved, in: checkout.path, terminalBundleID: terminalForCommands)
            report(outcome, success: "Started the \(starter.title) generator in a terminal. Press Check Folder when it finishes.")
        }
    }

    /// After the generator: keep its result, propose the starter's commands, and read the folder again.
    func finishScaffold(_ productID: UUID, exit: Int32) {
        genesisScaffolds[productID] = nil
        guard let product = product(productID), let checkout = product.primaryCheckout else { return }
        update(productID) { $0.genesis?.scaffoldExit = exit }
        if exit == 0, let starter = GenesisStarter.find(product.genesis?.starter) {
            ProjectGenesis.writeRunFile(for: starter, in: checkout.path)
            show("\(starter.title) is set up in \(product.name). Review its commands to use Play.")
        } else {
            show("The generator for \(product.name) stopped with code \(exit). Read the terminal, then run it again.", isError: true)
        }
        record("genesis.scaffold.done", product: product, detail: "exit=\(exit)")
        if let current = self.product(productID) { Task { await refresh(current, announce: false) } }
    }

    /// For a generator that ran in an external terminal: looks at the folder to see whether it produced anything.
    func checkScaffoldFolder(_ product: Product) {
        guard let checkout = product.primaryCheckout else { return }
        let items = ((try? FileManager.default.contentsOfDirectory(atPath: checkout.path)) ?? []).filter { ![".git", ".DS_Store", ".forgedeck"].contains($0) }
        if items.isEmpty {
            show("\(abbreviate(checkout.path)) is still empty. Wait for the generator, or run it again.", isError: true)
        } else {
            finishScaffold(product.id, exit: 0)
        }
    }

    // MARK: Approving

    /// Keeps the approval on the product, adds the planned environments and variable names the person chose, and makes
    /// the plan the build runs as. An agent writes its tasks for review under Plans; nothing is built before that.
    func approveBlueprint(_ product: Product, stack: Blueprint.Stack, note: String?, addProduction: Bool, addVariables: Bool, startAgent: Bool = true) {
        guard !product.isDemo else { return show("\(product.name) is a demo product. Its blueprint is a fixture.", isError: true) }
        guard let file = blueprintFiles[product.id], let blueprint = file.blueprint, file.isApprovable else {
            return show("The blueprint changed or has problems. Review it again.", isError: true)
        }
        let structure = (blueprint.structure ?? []).prefix(8).map { folder in folder.purpose.map { "\(folder.path) (\($0))" } ?? folder.path }
        update(product.id) { product in
            product.genesis?.approvedStack = stack.name
            product.genesis?.approvedAt = .now
            product.genesis?.phase = .building
            product.genesis?.architecture = blueprint.summary + (structure.isEmpty ? "" : " Structure: " + structure.joined(separator: "; ") + ".")
            product.genesis?.plannedProduction = blueprint.productionLine
            for part in stack.parts ?? [stack.name] where !product.stack.contains(part) { product.stack.append(part) }
            product.lifecycle = .active
            if addProduction {
                if blueprint.production?.staging == true, product.environment(tier: .staging) == nil {
                    product.environments.append(ProductEnvironment(name: "Staging", tier: .staging))
                }
                if product.environment(tier: .production) == nil {
                    product.environments.append(ProductEnvironment(name: "Production", tier: .production))
                }
            }
        }
        if addVariables {
            let taken = Set(portfolio.variables.filter { $0.scope.productID == product.id }.map(\.key))
            for variable in blueprint.variables ?? [] where !taken.contains(variable.name) {
                var definition = VariableDefinition()
                definition.key = variable.name
                definition.scope = .product(product.id)
                definition.isSecret = variable.secret ?? true
                definition.allowedTiers = BlueprintCheck.tiers(variable)
                definition.isRequired = true
                definition.note = (variable.why.map { $0 + ". " } ?? "") + "From the blueprint: add the value when you have it."
                portfolio.variables.append(definition)
            }
            save()
        }
        record("genesis.approve", product: product, detail: "stack=\(stack.name) production=\(addProduction) variables=\(addVariables ? (blueprint.variables ?? []).count : 0)")
        sheet = nil
        startBuildPlan(product, stack: stack, note: note, startAgent: startAgent)
    }

    /// Makes the build's plan from the approved blueprint and has the agent write its tasks, in a fresh session so the
    /// skills chosen during review load. The blueprint's session only waited for approval, so it is closed.
    @discardableResult
    func startBuildPlan(_ product: Product, stack: Blueprint.Stack, note: String?, startAgent: Bool = true) -> FeaturePlan? {
        guard let current = self.product(product.id), let checkout = checkout(for: current) else { return nil }
        guard let blueprint = blueprint(current)?.blueprint else {
            show("\(current.name)'s blueprint is missing, so there is nothing to plan the build from.", isError: true)
            return nil
        }
        let brief = GenesisPrompt.buildBrief(current, blueprint: blueprint, stack: stack, note: note,
                                             skills: SkillSuggestions.activeNames(current), cli: cliCommand)
        guard let plan = beginPlan(brief, issue: nil, in: current) else { return nil }
        update(current.id) { $0.genesis?.buildPlan = plan.id }
        guard startAgent else { return plan }
        for session in terminals.sessions(for: current.id) where session.launch.kind == .agent && session.title.hasPrefix("Plan · ") && session.isRunning {
            terminals.close(session)
        }
        guard let updated = self.product(current.id) else { return plan }
        startSetupAgent(updated, checkout: checkout, prompt: FeaturePlans.planPrompt(plan, issue: nil, product: updated),
                        title: "Plan: Build", audit: "plan.start")
        show("Approved. \(AgentCatalog.name(portfolio.agentProgram(for: updated))) is writing the build plan for \(updated.name) with \(stack.name). Review it under Plans when it's ready.")
        return plan
    }

    /// The stack the person approved, from the blueprint's options when it is one of them.
    private func approvedStack(_ product: Product) -> Blueprint.Stack? {
        guard let name = product.genesis?.approvedStack else { return nil }
        let blueprint = blueprint(product)?.blueprint
        return ([blueprint?.stack].compactMap { $0 } + (blueprint?.alternatives ?? [])).first { $0.name == name } ?? Blueprint.Stack(name: name)
    }

    /// Resumes a build approved before plans. A planning session still open in a built-in terminal gets one line;
    /// otherwise a new one starts.
    func sendBuild(_ product: Product, stack: String, note: String?, resuming: Bool = false) {
        guard let current = self.product(product.id), let checkout = checkout(for: current) else { return }
        if !resuming, let session = agentSession(current) {
            session.view.pasteText(GenesisPrompt.approvalMessage(stack: stack, note: note, skills: SkillSuggestions.activeNames(current)))
            // The paste lands asynchronously; Return goes after it.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                session.send("\r")
            }
            watchAgentFiles(current) { [weak session] in session?.isRunning == true }
            terminals.select(session)
            show("Approved. \(AgentCatalog.name(portfolio.agentProgram(for: current))) is building \(current.name) with \(stack).")
            return
        }
        let prompt = GenesisPrompt.build(current, stack: stack, note: note, cli: cliCommand, resuming: resuming)
        startSetupAgent(current, checkout: checkout, prompt: prompt, title: "Build", audit: "genesis.build")
    }

    /// Picks up where setup stopped: planning again, the build plan again, or the generator again.
    func continueGenesis(_ product: Product) {
        guard let genesis = product.genesis else { return }
        if !genesis.usesAgent { return runStarter(product) }
        if let stack = genesis.approvedStack {
            guard let id = genesis.buildPlan else { return sendBuild(product, stack: stack, note: nil, resuming: true) }
            guard let plan = self.plan(id, in: product.id) else {
                if let chosen = approvedStack(product) { startBuildPlan(product, stack: chosen, note: nil) }
                return
            }
            if plan.phase == .planning, let checkout = checkout(for: product) {
                updatePlan(plan.id, in: product.id) { $0.requestedAt = .now }
                startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(plan, issue: nil, product: product),
                                title: "Plan: Build", audit: "plan.start")
            } else {
                openBuildPlan(product)
            }
        } else {
            startGenesisPlan(product)
        }
    }

    /// The build plan: its review while it waits for approval, otherwise the Plans tab.
    func openBuildPlan(_ product: Product) {
        guard let id = product.genesis?.buildPlan, let plan = self.plan(id, in: product.id) else { return }
        if plan.phase == .ready {
            sheet = .plan(productID: product.id, planID: plan.id)
        } else {
            route = .product(product.id)
            productTab = .plans
        }
    }

    func finishGenesis(_ product: Product) {
        update(product.id) { $0.genesis?.phase = .finished; $0.genesis?.finishedAt = .now }
        record("genesis.finish", product: product, detail: "")
        show("\(product.name) is set up. The checklist is closed; its brief stays in the agent's context.")
    }

    /// `gh repo create`, private, with origin set and nothing pushed, after a press and hold.
    func createGitHubRepository(_ product: Product) {
        guard let checkout = checkout(for: product) else { return }
        guard let gh = ExecutableLocator.find("gh") else {
            return show("The GitHub CLI (gh) is not installed. Install it, run gh auth login, then try again.", isError: true)
        }
        let arguments = GenesisGitHub.createArguments(name: product.slug, folder: checkout.path)
        sheet = .confirm(ConfirmRequest(
            title: "Create a GitHub repository",
            message: "Creates a private repository named \(product.slug) under your GitHub account and sets it as origin for \(product.name). Nothing is pushed.",
            checks: [.init(label: "Command", meta: (["gh"] + arguments.map { $0 == checkout.path ? abbreviate($0) : $0 }).joined(separator: " "), ok: true),
                     .init(label: "Visibility", meta: "Private", ok: true)],
            footnote: "A remote write. It is written to the audit log.",
            confirmLabel: "Hold to Create",
            requiresHold: true,
            action: { [weak self] in
                guard let self else { return }
                let result = try? await SystemProcessRunner().run(ProcessRequest(executable: gh, arguments: arguments,
                                                                                  workingDirectory: URL(fileURLWithPath: checkout.path), timeout: 60))
                guard let result, result.ok else {
                    let reason = result.map { Redactor().redact($0.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? "gh did not start"
                    return self.show("GitHub didn't create the repository: \(reason)", isError: true)
                }
                if let url = GenesisGitHub.createdURL(result.stdout + " " + result.stderr) {
                    _ = self.addRepository(url, original: url.webURL, group: product.group, to: product.id)
                }
                self.record("genesis.github", product: product, detail: "repo=\(product.slug) visibility=private")
                self.show("Created the private repository \(product.slug). Push when you're ready.")
                if let current = self.product(product.id) { await self.refresh(current, announce: false) }
            }))
    }
}

// MARK: The sheet

struct NewProjectSheet: View {
    enum Mode: Hashable { case agent, starter }
    /// A short idea the agent turns into a blueprint, a starter kit's kickoff prompt filled with the idea, or a full
    /// kickoff prompt. The last two become a plan of tasks.
    enum Source: Hashable { case idea, kit, kickoff }

    /// Snapshot mode opens the sheet filled in, in this mode.
    static var preset: Mode?
    /// Snapshot mode opens the sheet on a filled-in kickoff prompt.
    static var presetKickoff = false
    /// Snapshot mode opens the sheet on this starter kit.
    static var presetKit: String?
    static var presetDesign: String?
    static var presetCategory: StarterKit.Category?
    /// Snapshot mode shows these as attached files. They need not exist.
    static var presetAttachments: [ProjectAttachments.Item] = []
    /// Snapshot mode fills the idea with this instead of the kit's sample.
    static var presetIdea: String?

    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var idea = ""
    @State private var source: Source = .idea
    @State private var kickoff = ""
    @State private var kitID = StarterKit.all[0].id
    @State private var kitCategory: StarterKit.Category?
    /// The design skill for a kit that offers a choice. nil: the kit's first.
    @State private var designID: String?
    /// The kit whose prompt was opened for editing. Its skills still come with the project.
    @State private var editedKit: String?
    @State private var skillsFirst = true
    @State private var parent = ""
    @State private var folder = ""
    @State private var folderEdited = false
    @State private var mode: Mode = .agent
    @State private var preference = ""
    @State private var starterID = "nextjs"
    @State private var initializeGit = true
    @State private var useExisting = false
    @State private var installed: Set<String>?
    @State private var creating = false
    @State private var error: String?
    /// The agent and model the product starts with. "" until the sheet appears, then the one in Settings.
    @State private var program = ""
    @State private var agentModel = ""
    /// Files and folders to copy into the project for the agent to read.
    @State private var attachments: [ProjectAttachments.Item] = []
    @State private var attachmentProblem: String?
    @State private var dropTargeted = false
    @FocusState private var nameFocused: Bool

    private var chosenProgram: String { program.isEmpty ? model.portfolio.settings.aiAgentProgram : program }
    private var agent: String { AgentCatalog.name(chosenProgram) }
    private var agentInstalled: Bool { installed?.contains(chosenProgram) ?? true }
    /// A kit or a pasted prompt: both become a plan of tasks.
    private var isKickoff: Bool { source != .idea }
    private var starter: GenesisStarter? { mode == .starter && !isKickoff ? GenesisStarter.find(starterID) : nil }
    /// The kit this project starts from: the one picked, or the one whose prompt is being edited.
    private var kit: StarterKit? {
        switch source {
        case .kit: StarterKit.find(kitID)?.choosing(design: designID)
        case .kickoff: StarterKit.find(editedKit)?.choosing(design: designID)
        case .idea: nil
        }
    }
    private var kickoffText: String { source == .kit ? kit?.kickoff(name: name, idea: idea) ?? "" : kickoff }

    private var request: GenesisRequest {
        var request = GenesisRequest(name: name, idea: source == .idea ? idea : "", parent: parent, folder: folder, preference: mode == .agent && !isKickoff ? preference : "",
                       starter: starter, useExistingFolder: useExisting, initializeGit: initializeGit,
                       // The Settings agent with no model of its own keeps following Settings.
                       agentProgram: chosenProgram == model.portfolio.settings.aiAgentProgram && agentModel.isEmpty ? nil : chosenProgram,
                       agentModel: agentModel.isEmpty ? nil : agentModel, kickoff: isKickoff ? kickoffText : nil)
        request.skillsFirst = isKickoff && skillsFirst
        request.kit = kit
        request.attachments = attachments.map(\.path)
        return request
    }

    private var destination: GenesisDestination { ProjectGenesis.check(request, existing: model.portfolio.products) }

    private var canCreate: Bool {
        guard destination.canCreate, !creating else { return false }
        if source == .kit { return agentInstalled && kit != nil && !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if isKickoff { return agentInstalled && !kickoff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch mode {
        case .agent: return agentInstalled && !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .starter: return starter.map { $0.tool == nil || installed?.contains($0.tool!) != false } ?? false
        }
    }

    var body: some View {
        SheetPanel(width: 680) {
            SheetHeader(icon: .sparkle, title: "New Project",
                        message: "Describe what you want to build. \(Brand.name) makes the folder and the product. \(agent) can plan the stack with you. Nothing is installed or published until you approve it.")
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    section("What are we building?") { what }
                    section("Where should it live?") { location }
                    section("How should it be set up?") { setup }
                }
                .padding(.horizontal, Space.xl).padding(.bottom, Space.sm)
            }
            .frame(maxHeight: 560)
            SheetFooter(note: error ?? footnote) {
                Button("Cancel") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
                Button(creating ? "Creating…" : isKickoff && skillsFirst ? (kit == nil ? "Create and Suggest Skills" : "Create and Pick Skills") : mode == .agent || isKickoff ? "Create and Plan" : "Create Project") { create() }
                    .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction).disabled(!canCreate)
            }
        }
        .onAppear {
            if parent.isEmpty { parent = model.defaultProjectParent }
            if program.isEmpty { program = model.portfolio.settings.aiAgentProgram }
            if let preset = Self.preset {
                mode = preset
                attachments = Self.presetAttachments
                parent = "/tmp"
                name = "Subscription Desk"
                folder = "subscription-desk"
                idea = "A SaaS app for managing customer subscriptions, with a web dashboard, PostgreSQL, Stripe billing, and a production deployment."
                if Self.presetKickoff {
                    source = .kickoff
                    kickoff = "# Subscription Desk kickoff\n\nBuild a subscription dashboard for small SaaS teams.\nStack: Next.js, PostgreSQL, Stripe.\nPhase 1: accounts and plans. Phase 2: billing. Phase 3: reports.\nEvery phase ships with tests that pass."
                }
                if let presetKit = Self.presetKit {
                    source = .kit
                    kitID = presetKit
                    designID = Self.presetDesign
                    kitCategory = Self.presetCategory
                    if StarterKit.find(presetKit)?.category == .games {
                        name = "Island Tycoon"
                        folder = "island-tycoon"
                        idea = "A tycoon game where players build and upgrade a tropical island resort, hire staff, and welcome visitors. Short sessions on phones."
                    } else {
                        idea = "Subscription management for small SaaS teams: plans, billing, invoices, and a dashboard of who pays what."
                    }
                    if let presetIdea = Self.presetIdea { idea = presetIdea }
                }
            }
            nameFocused = true
        }
        .task {
            let agents = AgentCatalog.all.map(\.program)
            installed = await Task.detached { Set(ProjectGenesis.installedTools() + agents.filter { ExecutableLocator.find($0) != nil }) }.value
        }
    }

    private var footnote: String {
        if let kit, source == .kit {
            return skillsFirst ? "The \(kit.title) kit's skills wait for you to install them, then \(agent) turns the kit's prompt into a plan of tasks. Nothing is built until you approve it."
                : "\(agent) turns the kit's prompt into a plan of tasks. Nothing is built until you approve it."
        }
        if isKickoff {
            return skillsFirst ? "\(agent) suggests skills first, then turns your prompt into a plan of tasks. Nothing is built until you approve it."
                : "\(agent) turns your prompt into a plan of tasks. Nothing is built until you approve it."
        }
        return mode == .agent ? "\(agent) researches the stack and writes a blueprint. It builds only after you approve."
            : "The generator runs in a terminal you can see. Its commands are proposed for Play."
    }

    private func create() {
        creating = true
        error = nil
        let request = request
        Task {
            if let problem = await model.createProject(request) { error = problem }
            creating = false
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Text(title).kitType(.section).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var what: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            LabeledField(label: "Name") {
                KitField(placeholder: "Subscription Desk", text: $name).focused($nameFocused)
                    .onChange(of: name) { if !folderEdited { folder = ProjectGenesis.folderName(for: name) } }
            }
            SegmentedPill(options: [(Source.idea, "Describe the idea"), (.kit, "Start from a kit"), (.kickoff, "Paste a kickoff prompt")], selection: $source, stretch: true)
                .help("A kit is a kickoff prompt and skills for a kind of project. A kickoff prompt is the full brief you'd give an agent. Both become a plan of tasks you review.")
            if source == .kit {
                kitPicker
            } else if isKickoff {
                if let kit { editedKitRow(kit) }
                LabeledField(label: "Kickoff prompt",
                             hint: "\(agent) turns it into a plan of tasks with acceptance checks. \(kickoff.count.formatted()) / 250,000 characters") {
                    textArea($kickoff, placeholder: "Paste the prompt you'd give an agent to build this: what it is, the stack, phases, constraints, and how to check each part.",
                             height: 180, label: "Kickoff prompt")
                }
            } else {
                LabeledField(label: "The idea", hint: mode == .agent ? "Who it's for, what it does, and anything it must use. A sentence or a page." : "Optional. Goes in the README.") {
                    textArea($idea, placeholder: "A SaaS app for managing customer subscriptions, with a web dashboard, PostgreSQL, Stripe billing, and a production deployment.",
                             height: 84, label: "The idea")
                }
            }
            attachmentsField
        }
    }

    /// Specs, mockups, notes, or examples for the agent. Copied into the project when it is made; the originals stay put.
    private var attachmentsField: some View {
        let generatorOnly = starter?.needsEmptyFolder == true
        let total = attachments.reduce(Int64(0)) { $0 + $1.bytes }
        return LabeledField(label: "Files",
                            hint: attachmentProblem ?? (generatorOnly
                                ? "The \(starter?.title ?? "starter") generator needs an empty folder, so files aren't copied. Pick \(agent) recommends to use them."
                                : "Specs, designs, screenshots, or notes \(agent) reads before planning. Copied into \(ProjectAttachments.relativeFolder) and kept out of Git.")) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(attachments) { item in
                    HStack(spacing: Space.sm) {
                        Icon(item.isFolder ? .projects : .document, size: 12).foregroundStyle(Ink.text2)
                        Text(item.name).kitType(.label).lineLimit(1).truncationMode(.middle)
                        Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)).kitType(.meta, Ink.text3)
                        Spacer(minLength: Space.sm)
                        IconButton(.xmark, label: "Remove \(item.name)") {
                            attachments.removeAll { $0.id == item.id }
                            attachmentProblem = nil
                        }
                        .help("Leave \(item.name) out. The original isn't touched.")
                    }
                    .padding(.horizontal, Space.sm).frame(minHeight: Metric.controlHeight)
                    .hairlineBelow()
                    .help(abbreviate(item.path))
                }
                HStack(spacing: Space.sm) {
                    Icon(.attach, size: 12).foregroundStyle(dropTargeted ? Ink.accent : Ink.text3)
                    Text(attachments.isEmpty ? "Drop files or folders here" : "\(AppModel.count(attachments.count, "item")) · \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .kitType(.label, dropTargeted ? Ink.accent : Ink.text3)
                    Spacer(minLength: Space.sm)
                    Button("Add Files…") { chooseAttachments() }.buttonStyle(.kit(.secondary, compact: true))
                        .help("Choose files or folders to copy into the project")
                }
                .padding(.leading, Space.sm).padding(.trailing, Space.xs).frame(height: Metric.controlHeight)
            }
            .background(dropTargeted ? Ink.accent.soft(0.08) : Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous)
                .strokeBorder(dropTargeted ? Ink.accent : .clear, lineWidth: Metric.hairline))
            .opacity(generatorOnly ? 0.6 : 1)
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                DropImport.collect(providers) { urls in addAttachments(urls) }
                return true
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Files for the agent")
        }
    }

    private func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose files or folders for \(agent) to read. They are copied into the project; the originals stay where they are."
        if panel.runModal() == .OK { addAttachments(panel.urls) }
    }

    private func addAttachments(_ urls: [URL]) {
        do {
            let items = try urls.map { try ProjectAttachments.item(at: $0.path) }
            switch ProjectAttachments.adding(items, to: attachments) {
            case .success(let list): attachments = list; attachmentProblem = nil
            case .failure(let problem): attachmentProblem = problem.description
            }
        } catch {
            attachmentProblem = (error as? ProjectAttachments.Problem)?.description ?? error.localizedDescription
        }
    }

    /// The kits by category, the design skill for a kit that offers a choice, the idea that fills the kit's prompt,
    /// and a way to edit the whole prompt.
    private var kitPicker: some View {
        let shown = StarterKit.all.filter { kitCategory == nil || $0.category == kitCategory }
        return VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.xs) {
                FilterChip(label: "All", selected: kitCategory == nil) { kitCategory = nil }
                ForEach(StarterKit.Category.allCases, id: \.self) { category in
                    FilterChip(label: category.rawValue, selected: kitCategory == category) { kitCategory = category }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.sm), count: 3), spacing: Space.sm) {
                ForEach(shown) { kit in kitTile(kit) }
            }
            if let kit, !kit.designs.isEmpty { designChoice(kit) }
            LabeledField(label: "The idea", hint: "What it is and who it's for. The kit adds the stack, the steps, the checks, the skills, and projects to learn from.") {
                textArea($idea, placeholder: kit?.category == .games ? "An obby where players race through floating islands and unlock new worlds."
                                                                     : "A menu bar app that keeps a running list of what I worked on today.",
                         height: 84, label: "The idea")
            }
            if let kit, let other = kit.platformMismatch(in: idea) { platformWarning(kit, other: other) }
            if let kit { kitDetails(kit) }
        }
    }

    /// The idea names another kit's platform: building a Roblox idea with the Unity kit gives a Unity brief.
    private func platformWarning(_ kit: StarterKit, other: StarterKit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Icon(.alert, size: 12).foregroundStyle(Ink.warn)
            Text("Your idea mentions \(other.stack.first ?? other.title), but the \(kit.title) kit builds with \(kit.stack.joined(separator: " and ")).")
                .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.sm)
            Button("Use \(other.title)") {
                kitID = other.id
                designID = nil
                if let category = kitCategory, category != other.category { kitCategory = other.category }
            }
            .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
            .help("Switch to the \(other.title) kit: \(other.summary)")
        }
        .padding(Space.sm)
        .background(Ink.warn.soft(0.08), in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// The design skill the kit's interface is built with.
    private func designChoice(_ kit: StarterKit) -> some View {
        let chosen = kit.design(designID)
        return LabeledField(label: "Design skill", hint: chosen?.summary ?? "") {
            SegmentedPill(options: kit.designs.map { ($0.id, $0.title) },
                          selection: Binding(get: { chosen?.id ?? "" }, set: { designID = $0 }), stretch: true)
        }
    }

    /// What the kit brings: stack, tools, skills, the projects the agent learns from, and Edit Prompt.
    private func kitDetails(_ kit: StarterKit) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text("\(kit.stack.joined(separator: ", ")). The build wants \(kit.tools.formatted(.list(type: .and))). Skills: \(kit.skills.map(\.name).joined(separator: ", ")).")
                    .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.sm)
                Button("Edit Prompt") {
                    kickoff = kit.kickoff(name: name, idea: idea)
                    editedKit = kit.id
                    source = .kickoff
                }
                .buttonStyle(.kit(.link)).fixedSize()
                .help("Opens the kit's whole kickoff prompt, with your idea in it, to change before you create the project. The kit's skills still come with it.")
            }
            if !kit.references.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("The agent learns from").kitType(.labelMedium, Ink.text2)
                    ForEach(kit.references, id: \.repo) { reference in
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Button(reference.repo) { model.openLink(reference.url) }
                                .buttonStyle(.kit(.link)).fixedSize()
                                .help("Open \(reference.repo) on GitHub")
                            Text(reference.why).kitType(.meta, Ink.text3).lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
            }
        }
    }

    private func kitTile(_ kit: StarterKit) -> some View {
        let selected = kitID == kit.id
        return Button { kitID = kit.id; designID = nil } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Text(kit.title).kitType(.labelMedium, Ink.text).lineLimit(1)
                    Spacer(minLength: 0)
                    if selected { Icon(.check, size: 11).foregroundStyle(Ink.accent) }
                }
                Text(kit.summary).kitType(.meta, Ink.text3).lineLimit(3, reservesSpace: true).multilineTextAlignment(.leading)
                Text(kit.skillCount).kitType(.meta, Ink.text2)
            }
            .padding(Space.md).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Ink.accent.soft(0.08) : Ink.panel, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous)
                .strokeBorder(selected ? Ink.accent : Ink.line, lineWidth: selected ? 1.5 : Metric.hairline)) // grid: ok selection ring
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kit.title) kit: \(kit.summary). \(kit.skillCount)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Shown over a kit's prompt being edited: the kit's skills still come with the project unless it is removed.
    private func editedKitRow(_ kit: StarterKit) -> some View {
        HStack(spacing: Space.sm) {
            TagBadge("\(kit.title) kit · \(kit.skillCount)", tone: .accent)
            Text("Its skills come with the project.").kitType(.meta, Ink.text3)
            Spacer(minLength: Space.sm)
            Button("Leave Out the Kit") { editedKit = nil }.buttonStyle(.kit(.link)).fixedSize()
                .help("Keeps your prompt and leaves out the kit's skills")
        }
    }

    private func textArea(_ text: Binding<String>, placeholder: String, height: CGFloat, label: String) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder).kitType(.body, Ink.text3).padding(.horizontal, Space.sm).padding(.vertical, Space.sm).allowsHitTesting(false)
            }
            TextEditor(text: text).font(KitType.body.font).scrollContentBackground(.hidden).padding(Space.xs)
                .accessibilityLabel(label)
        }
        .frame(height: height)
        .background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
    }

    private var location: some View {
        let destination = destination
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .bottom, spacing: Space.md) {
                LabeledField(label: "In") {
                    HStack(spacing: Space.sm) {
                        Icon(.projects, size: 12).foregroundStyle(Ink.text2)
                        Text(abbreviate(parent)).kitType(.mono).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: Space.sm)
                        Button("Choose…") { chooseParent() }.buttonStyle(.kit(.secondary, compact: true))
                    }
                    .padding(.leading, Space.sm).padding(.trailing, Space.xs).frame(height: Metric.controlHeight)
                    .background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
                }
                LabeledField(label: "Folder") {
                    KitField(placeholder: "subscription-desk", text: Binding(get: { folder }, set: { folder = $0; folderEdited = true }), monospaced: true)
                }
                .frame(width: 220)
            }
            HStack(spacing: Space.sm) {
                let unnamed = folder.trimmingCharacters(in: .whitespaces).isEmpty
                Icon(unnamed ? .projects : destination.problems.isEmpty ? .check : .alert, size: 12)
                    .foregroundStyle(unnamed ? Ink.text3 : destination.problems.isEmpty ? Ink.ok : Ink.warn)
                Text(unnamed ? "Name the project to see where it goes" : abbreviate(destination.path)).kitType(.monoSmall, Ink.text2).lineLimit(1).truncationMode(.middle)
                if let state = destination.state {
                    switch state {
                    case .new: TagBadge("New folder", tone: .ok)
                    case .emptyFolder: TagBadge("Empty folder", tone: .ok)
                    case .notEmpty(let count): TagBadge("Existing · \(count) item\(count == 1 ? "" : "s")", tone: .warn)
                    }
                }
            }
            ForEach(destination.problems.filter { !name.isEmpty || !$0.contains("name") }, id: \.self) { Text($0).kitType(.meta, Ink.warn).fixedSize(horizontal: false, vertical: true) }
            ForEach(destination.warnings, id: \.self) { Text($0).kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true) }
            if useExisting || destination.problems.contains(where: { $0.contains("set up in the existing folder") }) {
                Toggle("Set up in the existing folder. Nothing in it is changed or overwritten.", isOn: $useExisting)
                    .toggleStyle(.checkbox).kitType(.label, Ink.text2)
            }
        }
    }

    /// The agent and model this product starts with: planning, building, and every session after.
    private var agentChoice: some View {
        let inherited = model.portfolio.settings.model(for: chosenProgram)
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.md) {
                Text("Agent").kitType(.labelMedium)
                Picker("Agent", selection: Binding(get: { chosenProgram }, set: { program = $0; agentModel = "" })) {
                    ForEach(AgentCatalog.all) { spec in
                        let isInstalled = installed?.contains(spec.program) ?? true
                        Text(isInstalled ? spec.name : "\(spec.name) (not installed)").tag(spec.program)
                    }
                }
                .labelsHidden().fixedSize()
                .help("The AI agent that plans, builds, and later starts in this project. Change it any time in the product's Development tab.")
                Text("Model").kitType(.labelMedium)
                AgentModelPicker(agent: chosenProgram, current: agentModel, set: { agentModel = $0 },
                                 defaultLabel: inherited.map { "Settings (\($0))" } ?? "Agent default", labeled: false)
                Spacer(minLength: 0)
            }
            Text(chosenProgram == model.portfolio.settings.aiAgentProgram && agentModel.isEmpty
                 ? "Follows Settings › Agents until you pick another agent or model."
                 : "Kept for this project only. Settings stays as it is.")
                .kitType(.meta, Ink.text3)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            agentChoice
            if isKickoff {
                if !agentInstalled {
                    Text("\(agent) isn't installed. Choose another agent above.").kitType(.meta, Ink.warn)
                }
                Toggle(kit == nil ? "Suggest skills first" : "Pick the kit's skills first", isOn: $skillsFirst).toggleStyle(.checkbox).kitType(.label, Ink.text2)
                    .help(kit == nil ? "\(agent) suggests skills for this project from your prompt. Install the ones you want, then Start Planning opens a fresh session that has them."
                                     : "The kit's skills wait on the Plans tab. Install the ones you want, then Start Planning opens a fresh session that has them.")
                steps(["Makes the folder\(initializeGit ? " and a Git repository" : "") and adds \(name.isEmpty ? "the product" : name) to \(Brand.name)"]
                      + (skillsFirst ? [kit.map { "The \($0.title) kit's \($0.skillCount) wait on the Plans tab. You install the ones you want, then press Start Planning" }
                                        ?? "\(agent) suggests skills from your prompt. You install the ones you want, then press Start Planning"] : [])
                      + ["\(agent) reads your prompt, asks questions if something is unclear, and writes a plan: tasks with acceptance checks",
                       "You review the plan under Plans: untick tasks, add notes, then approve",
                       "Tasks run one at a time in fresh sessions. Tick Continue automatically to run them back to back"])
            } else {
                SegmentedPill(options: [(Mode.agent, "\(agent) recommends"), (.starter, "I'll pick a starter")], selection: $mode, stretch: true)
                switch mode {
                case .agent:
                    VStack(alignment: .leading, spacing: Space.sm) {
                        LabeledField(label: "Stack preference", hint: "Optional. Leave it empty and \(agent) recommends one, with alternatives and reasons.") {
                            KitField(placeholder: "Next.js with PostgreSQL", text: $preference)
                        }
                        if !agentInstalled {
                            Text("\(agent) isn't installed. Choose another agent above, or pick a starter.").kitType(.meta, Ink.warn)
                        }
                        steps(["Makes the folder\(initializeGit ? " and a Git repository" : "") and adds \(name.isEmpty ? "the product" : name) to \(Brand.name)",
                               "\(agent) researches the stack and writes a blueprint: stack, structure, environments, variables",
                               "You review the blueprint here and approve it",
                               "\(agent) builds it, checks that it runs, and proposes commands, environments, and skills"])
                    }
                case .starter:
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)], spacing: Space.sm) {
                        ForEach(GenesisStarter.all) { starter in starterTile(starter) }
                    }
                }
            }
            Toggle("Create a Git repository", isOn: $initializeGit).toggleStyle(.checkbox).kitType(.label, Ink.text2)
        }
    }

    private func steps(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Text("\(index + 1)").kitType(.meta, Ink.accent).monospacedDigit().frame(width: 12, alignment: .trailing)
                    Text(line).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(Space.md).frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.accent.soft(0.06), in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
    }

    private func starterTile(_ starter: GenesisStarter) -> some View {
        let missing = starter.tool.flatMap { tool in installed.map { $0.contains(tool) ? nil : tool } ?? nil }
        let selected = starterID == starter.id
        return Button { starterID = starter.id } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Text(starter.title).kitType(.labelMedium, Ink.text)
                    Spacer(minLength: 0)
                    if let missing { TagBadge("Needs \(missing)", tone: .warn) } else if selected { Icon(.check, size: 11).foregroundStyle(Ink.accent) }
                }
                Text(starter.summary).kitType(.meta, Ink.text3).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(Space.md).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Ink.accent.soft(0.08) : Ink.panel, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous)
                .strokeBorder(selected ? Ink.accent : Ink.line, lineWidth: selected ? 1.5 : Metric.hairline)) // grid: ok selection ring
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(starter.title): \(starter.summary)\(missing.map { ". Needs \($0)" } ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that will hold the new project's folder."
        panel.directoryURL = URL(fileURLWithPath: parent)
        if panel.runModal() == .OK, let url = panel.url { parent = url.path }
    }
}
