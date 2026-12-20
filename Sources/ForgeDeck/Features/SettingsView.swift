import AppKit
import ForgeDeckKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, launching, services, overseer, notifications, remote, remoteMac, data, cli, diagnostics
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .launching: "Launching"
        case .services: "Services"
        case .overseer: "Overseer"
        case .notifications: "Notifications"
        case .remote: "Forge Remote"
        case .remoteMac: "Remote Mac"
        case .data: "Privacy & Data"
        case .cli: "Command Line"
        case .diagnostics: "Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .launching: "terminal"
        case .services: "wand.and.stars"
        case .overseer: "person.2.badge.gearshape"
        case .notifications: "bell.badge"
        case .remote: "iphone.radiowaves.left.and.right"
        case .remoteMac: "laptopcomputer.and.arrow.down"
        case .data: "lock.shield"
        case .cli: "chevron.left.forwardslash.chevron.right"
        case .diagnostics: "stethoscope"
        }
    }
}

@Observable
final class SettingsState {
    static let shared = SettingsState()
    var tab: SettingsTab = .general
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var state = SettingsState.shared
        TabView(selection: $state.tab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab).tabItem { Label(tab.title, systemImage: tab.symbol) }.tag(tab)
            }
        }
        .frame(width: 700)
        .noInitialFocus()
    }

    @ViewBuilder private func page(_ tab: SettingsTab) -> some View {
        @Bindable var model = model
        Form {
            switch tab {
            case .general:
                Section("Appearance") {
                    Picker("Appearance", selection: $model.portfolio.settings.appearance) {
                        Text("Match the Mac").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    TextField("Workspace name", text: Binding(get: { model.organizationName }, set: { name in
                        if model.portfolio.organizations.isEmpty { model.portfolio.organizations = [Organization(name: name)] } else { model.portfolio.organizations[0].name = name }
                    }))
                    Toggle("Show \(Brand.name) in the menu bar", isOn: $model.portfolio.settings.showMenuBarExtra)
                }
                Section {
                    Toggle("Check sources in the background", isOn: $model.portfolio.settings.pollingEnabled)
                    Picker("Every", selection: $model.portfolio.settings.pollingIntervalSeconds) {
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                        Text("15 minutes").tag(900)
                        Text("1 hour").tag(3_600)
                    }
                    .disabled(!model.portfolio.settings.pollingEnabled)
                } header: { Text("Refresh") } footer: {
                    Text("Local Git state is read from disk. GitHub, status endpoints, and metrics sources are read-only network requests. Archived and demo products are never polled.")
                }
                Section("Keyboard") {
                    LabeledContent("Command palette", value: "⌘K")
                    LabeledContent("Open in terminal", value: "⌘O")
                    LabeledContent("Open in editor", value: "⌘⇧O")
                    LabeledContent("Refresh this page", value: "⌘R")
                    LabeledContent("Production / Staging context", value: "⌘⇧E")
                    LabeledContent("Pages", value: "⌘1 – ⌘8")
                }
            case .launching:
                let terminals = model.launcher.installed(KnownApps.terminals)
                let editors = model.launcher.installed(KnownApps.editors)
                Section {
                    Picker("Open terminals", selection: Binding(get: { model.portfolio.settings.terminalPlacement ?? "embedded" },
                                                                set: { model.portfolio.settings.terminalPlacement = $0 })) {
                        Text("Inside \(Brand.name)").tag("embedded")
                        Text("In the terminal app below").tag("external")
                    }
                    Picker("Terminal app", selection: $model.portfolio.settings.preferredTerminalBundleID) {
                        ForEach(terminals) { Text($0.verified ? $0.name : "\($0.name) (not verified)").tag($0.bundleID) }
                    }
                    Picker("Editor", selection: $model.portfolio.settings.preferredEditorBundleID) {
                        ForEach(editors) { Text($0.name).tag($0.bundleID) }
                    }
                    Picker("AI agent", selection: $model.portfolio.settings.aiAgentProgram) {
                        ForEach(AgentCatalog.all) { spec in
                            Text(ExecutableLocator.find(spec.program) == nil ? "\(spec.name) (not installed)" : spec.name).tag(spec.program)
                        }
                    }
                    let agent = model.portfolio.settings.aiAgentProgram
                    AgentModelPicker(agent: agent, current: model.portfolio.settings.agentModels?[agent] ?? "") { value in
                        var models = model.portfolio.settings.agentModels ?? [:]
                        models[agent] = value.isEmpty ? nil : value
                        model.portfolio.settings.agentModels = models.isEmpty ? nil : models
                    }
                } header: { Text("Open with") } footer: {
                    Text("The model applies each time the agent starts from \(Brand.name); Default uses the agent's own setting. A product can choose its own agent and model on its Development tab. Folders open through macOS, so no Automation or Accessibility permission is needed. Ghostty, Warp, and Zed follow their documentation and were not exercised on a test Mac. An AI agent starts in the project folder: \(Brand.name) sends it nothing.")
                }
                Section {
                    ForEach(model.portfolio.settings.projectRoots, id: \.self) { root in
                        LabeledContent(abbreviate(root)) {
                            Button("Remove") { model.portfolio.settings.projectRoots.removeAll { $0 == root } }
                        }
                    }
                    Button("Add Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url, !model.portfolio.settings.projectRoots.contains(url.path) {
                            model.portfolio.settings.projectRoots.append(url.path)
                        }
                    }
                } header: { Text("Code folders") } footer: {
                    Text("A list of the folders you keep projects in, for your own reference. Nothing is scanned until you choose folders in Add Product.")
                }
            case .services:
                Section {
                    ServicesEditor(url: ServicesFile.globalFile(model.contextLocation), template: ServicesFile.globalTemplate, privateFile: true)
                } header: { Text("Services for every project") } footer: {
                    Text("The tools your projects use for audio, video, images, 3D, and more, in plain Markdown. Every agent \(Brand.name) starts reads it, comments left out. Write key names only and store the values in Secrets; a Global secret reaches every project. A project's own services go on its MCP tab.")
                }
            case .overseer:
                OverseerSettingsView()
            case .notifications:
                NotificationsSettingsView()
            case .remote:
                ForgeRemoteSettingsView()
            case .remoteMac:
                RemoteMacSettingsView()
            case .data:
                Section {
                    Toggle("Ask for Touch ID or password before using production secrets", isOn: $model.portfolio.settings.requireAuthForProductionSecrets)
                    Picker("Hide a revealed secret after", selection: $model.portfolio.settings.revealTimeoutSeconds) {
                        Text("15 seconds").tag(15)
                        Text("30 seconds").tag(30)
                        Text("1 minute").tag(60)
                    }
                    Picker("Keep observations for", selection: $model.portfolio.settings.cacheRetentionDays) {
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("1 year").tag(365)
                    }
                } header: { Text("Privacy") } footer: {
                    Text("Secret values live in the macOS Keychain and nowhere else. \(Brand.name) has no account, no server, and sends no telemetry.")
                }
                Section {
                    LabeledContent("Data folder") {
                        Button(abbreviate(model.store.location.directory.path)) { NSWorkspace.shared.activateFileViewerSelecting([model.store.location.directory]) }
                            .buttonStyle(.link)
                    }
                    LabeledContent("Configuration") {
                        HStack {
                            Button("Export…") { model.exportConfiguration() }
                            Button("Import…") { model.importConfiguration() }
                        }
                    }
                    LabeledContent("Keys") {
                        Text("The configuration export leaves secrets out. Move them with Secrets Vault › Move Keys, sealed with a passphrase.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Cached observations") { Button("Clear Cache") { model.clearCache() } }
                    LabeledContent("Demo products") {
                        HStack {
                            Button("Add 3") { model.addDemo(count: 3) }
                            Button("Add All 8") { model.addDemo(count: 8) }
                            Button("Remove") { model.removeDemo() }.disabled(!model.hasDemo)
                        }
                    }
                } header: { Text("Data") } footer: {
                    Text("An export holds products, environments, and variable names. Every credential becomes a placeholder to enter again. Clearing the cache keeps products and settings.")
                }
            case .cli:
                Section {
                    LabeledContent("Status", value: model.cliInstalledPath.map { "Installed at \(abbreviate($0))" } ?? "Not installed")
                    LabeledContent("Install") { Button(model.cliInstalledPath == nil ? "Install in ~/.local/bin" : "Reinstall") { model.installCLI() } }
                } header: { Text("\(Brand.cliName) command") } footer: {
                    Text("Creates one link to this app's binary. Your shell profile is not changed: add ~/.local/bin to PATH yourself if it is not there. The command shares the app's code signature, so it reads the same Keychain items.")
                }
                Section {
                    let _ = model.skillVersion
                    LabeledContent("Claude Code", value: model.isSkillInstalled ? "Installed in ~/.claude/skills/\(ForgeDeckSkill.name)" : "Not installed")
                    LabeledContent("Skill") {
                        HStack {
                            Button(model.isSkillInstalled ? "Update" : "Install") { model.installSkill() }
                            if model.isSkillInstalled { Button("Remove") { model.removeSkill() } }
                        }
                    }
                } header: { Text("Agent skill") } footer: {
                    Text("A short skill that tells Claude Code how to find a product and read only the context a task needs, through \(Brand.cliName). Claude Code loads its one-line description in every session and reads the rest only when you mention a product. It adds two commands: /\u{2060}products lists your products, numbered, and /\u{2060}product <number or name> puts the session on one. Forge Remote always has them, and \(Brand.name) keeps them up to date.")
                }
                CLICommandsSection()
            case .diagnostics:
                Section("This Mac") {
                    if let steps = model.doctorSteps[DoctorTarget.toolchain.id] {
                        ForEach(steps) { step in LabeledContent(step.title, value: step.detail) }
                    } else {
                        Text("Checking…").foregroundStyle(.secondary)
                    }
                    Button("Check Again") { model.runDoctor(.toolchain) }
                }
                Section("Data") {
                    let problems = IntegrityChecker.problems(in: model.portfolio)
                    LabeledContent("Integrity", value: problems.isEmpty ? "References are sound" : problems.joined(separator: "; "))
                    LabeledContent("Products", value: "\(model.products.count)")
                    LabeledContent("Schema", value: "version \(Portfolio.currentSchemaVersion)")
                    LabeledContent("Audit log") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.store.location.auditURL]) }
                    }
                }
                Section("About") {
                    LabeledContent("Version", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? CLI.version) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"))")
                    UpdatesRow()
                }
            }
        }
        .formStyle(.grouped)
        .fitsContent(max: 620)
        .onChange(of: model.portfolio.settings) { model.save() }
        .onAppear { if tab == .diagnostics, model.doctorSteps[DoctorTarget.toolchain.id] == nil, !Runtime.isAutomated { model.runDoctor(.toolchain) } }
    }
}

/// Categorized, copyable CLI and MCP command reference for Settings › Command Line.
private struct CLICommandsSection: View {
    @Environment(AppModel.self) private var model

    enum Category: String, CaseIterable, Identifiable {
        case portfolio = "Portfolio"
        case plans = "Plans & Issues"
        case agents = "Agents"
        case run = "Run & Secrets"
        case gitMCP = "Git & MCP"
        var id: String { rawValue }
    }

    struct CommandExample: Identifiable {
        let id: String
        let command: String
        let summary: String
        init(_ command: String, _ summary: String) {
            self.id = command
            self.command = command
            self.summary = summary
        }
    }

    @State private var category: Category = .portfolio

    private var cli: String { Brand.cliName }

    private var examples: [CommandExample] {
        switch category {
        case .portfolio:
            [
                CommandExample("\(cli) list [--json]", "List all products, status, and environments"),
                CommandExample("\(cli) find <words>", "Resolve a product by number or partial name"),
                CommandExample("\(cli) status [<product>] [--json]", "Active plans across portfolio, or one product's drift & incidents"),
                CommandExample("\(cli) attention [--wait] [--json]", "Everything waiting on you, with each agent's question and its reply command; --wait returns when something new arrives"),
                CommandExample("\(cli) open <product> [--editor]", "Open a product's folder in your terminal or editor"),
                CommandExample("\(cli) alerts [--json] | alerts ack|snooze <id>", "List or triage open incidents"),
                CommandExample("\(cli) refresh [<product>] | doctor [--json]", "Refresh live status or check toolchain & credentials"),
            ]
        case .plans:
            [
                CommandExample("\(cli) plan list [<product> | --all] [--phase ready|executing]", "List plans for one product or across the whole portfolio"),
                CommandExample("\(cli) plan show <product> [<plan-id>] [--json]", "Inspect steps, verification/review gates, checkpoints, and critiques"),
                CommandExample("\(cli) plan add|check <product> <file | ->", "Validate or submit a structured plan ready for review"),
                CommandExample("\(cli) plan step add|edit|remove|move <product> ...", "Add, edit, remove, or reorder steps on a plan"),
                CommandExample("\(cli) plan critique|review|mark-done|send-back <product> ...", "Run audits/reviews, accept findings, or resolve task gates"),
                CommandExample("\(cli) issue list|add|done|reopen|plan <product> ...", "Track local/GitHub issues or turn issues into a plan"),
                CommandExample("\(cli) memory [add|edit|remove|merge] <product> ...", "Read or update product rules and key facts"),
            ]
        case .agents:
            [
                CommandExample("\(cli) agents [--json]", "Live agent states, usage left, and overnight queue"),
                CommandExample("\(cli) terminal list [<product>] [--json]", "List live in-app terminals and their state"),
                CommandExample("\(cli) terminal tail <id | product> [--lines 60]", "Read recent ANSI-stripped output of a running terminal"),
                CommandExample("\(cli) reply <id | product> <choice | text> [--esc]", "Answer an agent's question: a menu choice by number or words, or typed text"),
                CommandExample("\(cli) terminal send <id | product> <text | --esc | --ctrl-c>", "Send raw input or an interrupt to any live terminal"),
                CommandExample("\(cli) request approve <product> [<plan-id>] [--answer 2.1=<text>]", "Approve a plan, answering its step questions"),
                CommandExample("\(cli) request start-task|pause|resume|restart <product>", "Control plan execution remotely"),
                CommandExample("\(cli) request switch <product> <agent>", "Hand off a running task to another agent"),
                CommandExample("\(cli) request queue|unqueue|start-queue|stop-queue", "Manage the overnight plan queue"),
            ]
        case .run:
            [
                CommandExample("\(cli) env list <product> --environment <name>", "Inspect variable names and scopes (never prints secret values)"),
                CommandExample("\(cli) exec --product <p> --environment <e> --profile <pr> -- <cmd>", "Run an allowlisted command with granted environment variables"),
                CommandExample("\(cli) actions list|run <product> [<label>]", "List actions or run an approved non-production local recipe"),
                CommandExample("\(cli) ci <product> [--brief | --fix]", "Inspect the newest failed GitHub Actions run or start a fix"),
                CommandExample("\(cli) context <product> --write | pack <product>", "Generate CONTEXT.md or build compressed repo maps"),
                CommandExample("\(cli) skills <product> [check|suggest|enable|disable]", "Inspect, validate, suggest, or toggle product skills"),
                CommandExample("\(cli) usage [--json] | audit [--limit 30]", "Check AI tool usage headroom or recent audit log"),
            ]
        case .gitMCP:
            [
                CommandExample("\(cli) git status [--json]", "List dirty, ahead, or behind real Git repos (skips non-repos)"),
                CommandExample("\(cli) git fetch | git sync [<product> | --all] [--stop]", "Fetch all repos or start/stop agent-driven sequential repo sync"),
                CommandExample("\(cli) mcp [<product>] [--json]", "Inspect configured MCP servers and production-reach flags"),
                CommandExample("\(cli) mcp-server", "Run ForgeDeck's built-in stdio MCP server (23 tools + resources)"),
                CommandExample("\(cli) releases <product> [--json] | leads <product>", "Check local/published versions or metrics/leads sources"),
                CommandExample("\(cli) links <product> | link <product> --site <name>", "Inspect or symlink WordPress plugins into Local sites"),
            ]
        }
    }

    private var mcpSnippet: String {
        let cmd = model.cliCommand
        return """
        {
          "mcpServers": {
            "forgedeck": {
              "command": "\(cmd)",
              "args": ["mcp-server"]
            }
          }
        }
        """
    }

    var body: some View {
        Section {
            Picker("Category", selection: $category) {
                ForEach(Category.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            ForEach(examples) { item in
                HStack(alignment: .center, spacing: Space.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.command)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                        Text(item.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Space.xs)
                    Button {
                        model.copy(item.command, message: "Copied command")
                    } label: {
                        Icon(.copy, size: 12).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Copy command")
                    .accessibilityLabel("Copy \(item.command)")
                }
                .padding(.vertical, 2)
            }
            if category == .gitMCP {
                LabeledContent("MCP config") {
                    Button("Copy .mcp.json Snippet") {
                        model.copy(mcpSnippet, message: "Copied .mcp.json snippet for \(Brand.name) MCP server")
                    }
                }
            }
        } header: { Text("Commands & MCP") } footer: {
            Text("Run `\(cli) help` in a terminal for every subcommand, flag, and exit code. Forge Remote automatically loads the built-in MCP server.")
        }
    }
}

/// Settings › Forge Remote: a Claude Code Remote Control server that can reach every product.
struct ForgeRemoteSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""

    var body: some View {
        let settings = model.remoteSettings
        let installed = ExecutableLocator.find(ForgeRemote.program) != nil
        Section {
            Toggle("Turn on Forge Remote", isOn: Binding(get: { settings.enabled }, set: { model.setRemote(enabled: $0) }))
                .disabled(!installed && !settings.enabled)
            LabeledContent("Status") {
                HStack(spacing: Space.sm) {
                    Text(model.remoteStatus).foregroundStyle(Ink.text2).lineLimit(2)
                    if model.remoteSession != nil { Button("Show Terminal") { model.showRemoteTerminal() } }
                }
            }
        } header: { Text("Forge Remote") } footer: {
            Text("Runs Claude Code's Remote Control in the background, in a Forge Session folder. Sessions start almost empty and find products through the forgedeck skill, reading only what a task needs. In the Claude app or claude.ai/code, start a new session on this Mac and name a product. Each session starts clean, so start a new one for each product. Only Claude Code has Remote Control; other agents keep working from the product pages.")
        }
        Section {
            LabeledContent("Session names start with") {
                TextField("", text: $name, prompt: Text("Forge Session"))
                    .labelsHidden()
                    .onSubmit { commitName() }
            }
            Picker("Approvals", selection: Binding(get: { settings.mode }, set: { mode in
                model.updateRemote { $0.permissionMode = mode.rawValue }
                model.restartRemote()
            })) {
                ForEach(ForgeRemoteSettings.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Keep this Mac awake while it runs", isOn: Binding(get: { settings.keepAwake }, set: { awake in
                model.updateRemote { $0.keepAwake = awake }
                model.restartRemote()
            }))
            LabeledContent("Forge Session folder") {
                Button(abbreviate(model.remoteWorkspace.folder.path)) { NSWorkspace.shared.activateFileViewerSelecting([model.remoteWorkspace.briefingFile]) }
                    .buttonStyle(.link)
            }
        } header: { Text("Sessions") } footer: {
            Text("Approvals come to your phone. Changing them restarts Forge Remote, which ends sessions that are open. The Mac stays awake but still sleeps when the lid closes. Production secrets need Touch ID at this Mac, so a remote session cannot use them. It runs while \(Brand.name) is open and starts again when \(Brand.name) opens.")
        }
        .onAppear { name = settings.name }
        .onDisappear { commitName() }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed != model.remoteSettings.name else { return }
        model.updateRemote { $0.name = trimmed.isEmpty ? "Forge Session" : trimmed }
        model.restartRemote()
    }
}

/// The model for one agent: the agent's own list when it has one, a few suggestions, or any name typed in.
struct AgentModelPicker: View {
    let agent: String
    /// The chosen model, or "" for the default.
    let current: String
    let set: (String) -> Void
    var defaultLabel = "Default"
    /// False inside a card row that already says "Model".
    var labeled = true
    @State private var options: [(id: String, name: String)] = []
    @State private var custom = ""

    var body: some View {
        let controls = HStack {
            Picker("", selection: Binding(get: { current }, set: { set($0) })) {
                Text(defaultLabel).tag("")
                ForEach(options, id: \.id) { option in Text(option.name == option.id ? option.id : "\(option.name)").tag(option.id) }
                if !current.isEmpty, !options.contains(where: { $0.id == current }) { Text(current).tag(current) }
            }
            .labelsHidden().fixedSize()
            TextField("or type a model", text: $custom).frame(width: 140).onSubmit { set(custom.trimmingCharacters(in: .whitespaces)); custom = "" } // grid: ok field width
        }
        Group {
            if labeled { LabeledContent("Model") { controls } } else { controls }
        }
        .task(id: agent) {
            guard let spec = AgentCatalog.spec(agent) else { options = []; return }
            options = Runtime.isAutomated ? spec.suggestedModels.map { (id: $0, name: $0) } : await AgentCatalog.models(spec)
        }
    }
}

/// Picks an agent and its model in one menu, for one run: each installed agent opens a list with its usual model
/// for the product first, then every model it offers. Used by Open With, Start Next Task With, and moving a task.
struct AgentModelMenu<Label: View>: View {
    @Environment(AppModel.self) private var model
    var product: Product?
    /// An agent to leave out, such as the one a task already runs on.
    var excluding: String?
    /// Extra words after an agent's name, such as its usage left.
    var detail: (String) -> String? = { _ in nil }
    let action: (_ program: String, _ model: String?) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            let specs = AgentCatalog.installed().filter { $0.program != excluding }
            if specs.isEmpty { Text("No other agent is installed") }
            ForEach(specs) { spec in
                let usual = model.portfolio.agentModel(for: product, program: spec.program)
                Menu(spec.name + (detail(spec.program).map { " · \($0)" } ?? "")) {
                    Button("Usual model (\(usual ?? "agent default"))") { action(spec.program, nil) }
                    Divider()
                    ForEach(AgentModelOption.options(spec, listed: model.agentModelLists[spec.program], current: usual)) { option in
                        Button(option.name == option.id ? option.id : "\(option.name) (\(option.id))") { action(spec.program, option.id) }
                    }
                }
            }
        } label: { label() }
        .task { await model.loadAgentModels() }
    }
}

// MARK: Menu bar

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let products = model.activeProducts
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(Brand.name).kitType(.section)
                Spacer()
                Text(PortfolioPulse.headline(portfolio: model.portfolio, cache: model.cache, now: model.now)).kitType(.meta, Ink.text3).lineLimit(1)
            }
            .padding(Space.md)
            if !model.attentionIncidents.isEmpty {
                ForEach(model.attentionIncidents.prefix(3)) { incident in
                    HStack(spacing: Space.sm) {
                        Dot(color: Ink.err)
                        Text("\(model.product(incident.productID)?.name ?? ""): \(incident.title)").kitType(.label).lineLimit(1)
                        Spacer(minLength: Space.xs)
                        Button("Acknowledge") { model.acknowledge(incident) }.buttonStyle(.kit(.secondary, compact: true))
                    }
                    .padding(.horizontal, Space.md).padding(.vertical, Space.xs)
                }
                Ink.line.frame(height: Metric.hairline).padding(.vertical, Space.xs)
            }
            let favorites = products.filter(\.isFavorite).isEmpty ? Array(products.prefix(5)) : products.filter(\.isFavorite)
            if favorites.isEmpty {
                Text("No products yet").kitType(.label, Ink.text3).padding(Space.md)
            }
            ForEach(favorites) { product in
                HStack(spacing: Space.sm) {
                    ProjectIcon(product, size: 20)
                    Text(product.name).kitType(.labelMedium).lineLimit(1)
                    StatusPill(model.badge(product))
                    Spacer(minLength: Space.xs)
                    IconButton(.terminal, label: "Open \(product.name) in the terminal") { model.openTerminal(product) }.disabled(product.isDemo || !product.hasLocal)
                }
                .padding(.horizontal, Space.md).padding(.vertical, Space.xs)
            }
            Ink.line.frame(height: Metric.hairline).padding(.vertical, Space.xs)
            HStack {
                Button("Open \(Brand.name)") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(.kit(.secondary, compact: true))
                Button("Refresh") { Task { await model.refreshAll() } }.buttonStyle(.kit(.secondary, compact: true))
                IconButton(.notePad, label: "Issue Notes (⌃⌥⌘I)") { model.openNotesPanel() }.disabled(model.notesProducts.isEmpty)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.kit(.ghost, compact: true))
            }
            .padding(Space.md)
        }
        .frame(width: 340)
        .background(Ink.window)
    }
}

/// Settings › About: automatic checks, Check Now, and the last result.
struct UpdatesRow: View {
    @Environment(AppModel.self) private var model
    @AppStorage(UpdateSettings.autoKey) private var automatic = true

    private var status: String {
        if model.updateBusy { return model.updateProgress ?? "Checking…" }
        switch model.updateStatus {
        case .available(let release): return "\(release.version) is available"
        case .upToDate: return "Up to date"
        case .noDownload(let why), .failed(let why): return why
        case nil:
            let last = UserDefaults.standard.object(forKey: UpdateSettings.lastCheckKey) as? Date
            return last.map { "Checked \(RelativeTime.short($0, now: model.now))" } ?? "Not checked yet"
        }
    }

    var body: some View {
        if UpdateChecker.isValidRepository(UpdateSettings.repository) {
            Toggle("Check for updates once a day", isOn: $automatic)
                .help("Asks GitHub for the newest release of \(UpdateSettings.repository). Nothing about this Mac or your data is sent.")
            LabeledContent("Updates") {
                HStack(spacing: Space.sm) {
                    Text(status).foregroundStyle(Ink.text2).lineLimit(1)
                    if let release = model.availableUpdate {
                        Button("Install \(release.version)…") { model.sheet = .update(release) }
                    } else {
                        Button("Check Now") { Task { await model.checkForUpdates(userInitiated: true) } }.disabled(model.updateBusy)
                    }
                }
            }
        } else {
            LabeledContent("Updates", value: "This build has no update source. Rebuild with ./build.sh")
        }
    }
}
