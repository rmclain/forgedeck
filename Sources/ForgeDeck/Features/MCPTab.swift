import ForgeDeckKit
import SwiftUI

// The MCP tab: the MCP servers the product's agent loads when its next session starts, read from the agent's own config,
// the repository's .mcp.json, and its plugins. Add and Remove run the agent's `mcp add|remove` in the product's folder,
// so ForgeDeck never writes those files itself. A running session keeps the servers it started with.

extension AppModel {
    /// The servers the next session of the product's agent loads, and the folder it starts in.
    func mcpSessionServers(_ product: Product) -> [MCPSessionServer] {
        let program = portfolio.agentProgram(for: product)
        guard let checkout = product.primaryCheckout else { return [] }
        // refreshMCP already read every checkout's .mcp.json into mcpEntries.
        let entries = product.isDemo ? (DemoFixtures.mcp(for: product)?.connections.map(\.entry) ?? []) : mcpEntries
        return MCPEditor.servers(program: program, checkout: checkout.path, entries: entries)
    }

    /// Servers from the catalog that fit the product and its agent can add, leaving out ones that already load.
    /// The folder is read once per version of the product; a refresh of the configs keeps it.
    func mcpSuggestions(_ product: Product) -> [MCPSuggestion] {
        let all: [MCPSuggestion]
        let apps = installedApps
        if let cached = mcpSuggestionCache[product.id], cached.product == product, cached.apps == apps {
            all = cached.suggestions
        } else {
            // A demo product's folder is not real: its stack alone decides, and Add stays off for it.
            let signals = MCPSuggestions.signals(folders: product.isDemo ? [] : product.checkouts.map(\.path), stack: product.stack + product.tags)
            all = MCPSuggestions.suggestions(signals, robloxStudioInstalled: FileManager.default.isExecutableFile(atPath: MCPSuggestions.robloxStudioPath),
                                             apps: MCPApps.servers(installed: apps, signals: signals))
            mcpSuggestionCache[product.id] = (product, apps, all)
        }
        return MCPSuggestions.available(all, program: portfolio.agentProgram(for: product), loaded: mcpSessionServers(product).map(\.entry))
    }

    /// Adds a suggested server in the agent's narrowest scope.
    func addSuggestedMCPServer(_ suggestion: MCPSuggestion, to product: Product) async {
        guard let scope = MCPEditor.scopes(portfolio.agentProgram(for: product)).first else { return }
        _ = await addMCPServer(product, name: suggestion.name, kind: suggestion.kind, target: suggestion.target, scope: scope)
    }

    /// Runs `<agent> mcp add …` in the product's folder. Returns true when the agent added it.
    func addMCPServer(_ product: Product, name: String, kind: MCPAddKind, target: String, scope: MCPScope) async -> Bool {
        guard !product.isDemo else { show("\(product.name) is a demo product. Its MCP servers are a fixture.", isError: true); return false }
        let program = portfolio.agentProgram(for: product)
        let arguments: [String]
        do {
            arguments = try MCPEditor.addArguments(program: program, name: name, kind: kind, target: target, scope: scope)
        } catch {
            show("\(error)", isError: true)
            return false
        }
        let name = name.trimmingCharacters(in: .whitespaces)
        guard await runMCPCommand(product, program: program, arguments: arguments) else { return false }
        record("mcp.add", product: product, detail: "agent=\(program) name=\(name) scope=\(scope.rawValue) kind=\(kind.rawValue)")
        show("Added \(name). \(AgentCatalog.name(program)) loads it when the next session starts.")
        refreshMCP(only: product)
        return true
    }

    /// Asks first, then runs `<agent> mcp remove …`. Local, so one click with a verb.
    func confirmRemoveMCPServer(_ server: MCPSessionServer, from product: Product) {
        let program = portfolio.agentProgram(for: product)
        let wide = server.scope == .everyProject ? " It is set up for every project, so every \(AgentCatalog.name(program)) session stops loading it." : ""
        let shared = server.scope == .repository ? " It is removed from the repository's .mcp.json; commit that to remove it for everyone." : ""
        sheet = .confirm(ConfirmRequest(title: "Remove \(server.entry.name)?",
                                        message: "\(AgentCatalog.name(program)) stops loading it when the next session starts.\(wide)\(shared) A running session keeps it until it ends.",
                                        confirmLabel: "Remove", icon: .mcp) { [weak self] in
            await self?.removeMCPServer(server, from: product)
        })
    }

    func removeMCPServer(_ server: MCPSessionServer, from product: Product) async {
        guard !product.isDemo else { return show("\(product.name) is a demo product. Its MCP servers are a fixture.", isError: true) }
        let program = portfolio.agentProgram(for: product)
        let arguments: [String]
        do { arguments = try MCPEditor.removeArguments(program: program, server: server) } catch { return show("\(error)", isError: true) }
        guard await runMCPCommand(product, program: program, arguments: arguments) else { return }
        record("mcp.remove", product: product, detail: "agent=\(program) name=\(server.entry.name) scope=\(server.scope?.rawValue ?? "")")
        show("Removed \(server.entry.name). It is not loaded from the next session on.")
        refreshMCP(only: product)
    }

    private func runMCPCommand(_ product: Product, program: String, arguments: [String]) async -> Bool {
        guard let checkout = product.primaryCheckout, FileManager.default.fileExists(atPath: checkout.path) else {
            show("\(product.name) has no local folder to set the server up in.", isError: true)
            return false
        }
        guard let executable = ExecutableLocator.find(program) else {
            show("\(AgentCatalog.name(program)) is not installed.", isError: true)
            return false
        }
        mcpEditing = true
        defer { mcpEditing = false }
        let request = ProcessRequest(executable: executable, arguments: arguments, workingDirectory: URL(fileURLWithPath: checkout.path), timeout: 30)
        do {
            let result = try await SystemProcessRunner().run(request)
            guard result.ok else {
                let reason = Redactor().redact(result.stderr.isEmpty ? result.stdout : result.stderr)
                    .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? "it ended with an error"
                show("\(AgentCatalog.name(program)) refused: \(reason)", isError: true)
                return false
            }
            return true
        } catch {
            show("Could not run \(program) mcp: \(error.localizedDescription)", isError: true)
            return false
        }
    }
}

struct MCPTab: View {
    @Environment(AppModel.self) private var model
    let product: Product
    @State private var name = ""
    @State private var kind = MCPAddKind.command
    @State private var target = ""
    @State private var scope = MCPScope.folder

    var body: some View {
        let _ = model.mcpVersion
        let program = model.portfolio.agentProgram(for: product)
        let agent = AgentCatalog.name(program)
        let supported = MCPEditor.supports(program)
        let servers = model.mcpSessionServers(product)
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(title: "MCP Servers", subtitle: "What \(agent) loads when the next \(product.name) session starts. Read from \(agent)'s own config; changes take effect in new sessions.") {
                    if product.isDemo { DemoBadge() }
                    if model.mcpScanning || model.mcpEditing { ProgressView().controlSize(.small) }
                    IconButton(.sync, label: "Read the MCP configs again") { model.refreshMCP(only: product) }
                        .disabled(model.mcpScanning || product.isDemo)
                }
                .padding(Space.lg)
                if !supported {
                    Text("\(agent) is this product's agent. Showing and changing MCP servers works with Claude Code, Codex, and Antigravity; choose one on the Development tab, or set \(agent)'s servers in its own config.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md).hairlineAbove()
                } else if product.primaryCheckout == nil {
                    EmptyState(icon: .mcp, title: "No local folder", message: "MCP servers are set up per folder. Add \(product.name)'s folder in Settings first.", compact: true)
                        .hairlineAbove()
                } else {
                    if servers.isEmpty {
                        Text(model.mcpScanning ? "Reading configs…" : "No MCP servers load for \(product.name) yet. Add one below.")
                            .kitType(.label, Ink.text2).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Space.lg).padding(.vertical, Space.md).hairlineAbove()
                    }
                    ForEach(servers) { server in row(server) }
                }
            }
            .card()
            if let checkout = product.primaryCheckout, !product.isDemo {
                ProjectServicesCard(product: product, checkoutPath: checkout.path)
            }
            if supported, product.primaryCheckout != nil {
                let suggestions = model.mcpSuggestions(product)
                if !suggestions.isEmpty { suggestedCard(suggestions, program: program, agent: agent) }
                if MCPEditor.scopes(program).isEmpty {
                    Text("\(agent) keeps one list of MCP servers for every project, so \(Brand.name) doesn't add servers for it: a server added there would load in every project. Use Claude Code for a server only \(product.name) loads.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        .padding(Space.lg).frame(maxWidth: .infinity, alignment: .leading).card()
                } else {
                    addCard(program: program, agent: agent)
                }
            }
            Text("\(Brand.name) runs \(program) mcp add and \(program) mcp remove in \(product.name)'s folder, so \(agent) stays the only writer of its config. "
                 + "Servers that need a token are added in \(agent)'s own terminal, so the value never passes through \(Brand.name).")
                .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Space.xs)
        }
        .onAppear { if let first = MCPEditor.scopes(program).first, !MCPEditor.scopes(program).contains(scope) { scope = first } }
    }

    private func row(_ server: MCPSessionServer) -> some View {
        let entry = server.entry
        let production = entry.isNamedProduction
        return HStack(alignment: .top, spacing: Space.md) {
            Icon(entry.transport == .stdio ? .terminal : .globe, size: 13).foregroundStyle(production ? Ink.prod : Ink.text2)
                .frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(entry.name).kitType(.mono, Ink.text)
                    TagBadge(server.whereTitle, tone: server.scope == .everyProject ? .warn : .muted)
                    if production { TagBadge("Production", tone: .prod) }
                }
                Text([entry.host ?? entry.package ?? entry.program, entry.transport.rawValue.uppercased(), entry.reach.title].compactMap { $0 }.joined(separator: " · "))
                    .kitType(.meta, Ink.text3).lineLimit(1)
                if server.scope == nil {
                    Text("Comes with the plugin. Turn the plugin off in Claude Code to stop loading it.").kitType(.meta, Ink.text3)
                }
            }
            Spacer(minLength: Space.sm)
            if server.isRemovable {
                Button("Remove") { model.confirmRemoveMCPServer(server, from: product) }
                    .buttonStyle(.kit(.ghost, compact: true))
                    .disabled(product.isDemo || model.mcpEditing)
                    .help("Stop loading \(entry.name) in new sessions")
            }
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .background(production ? Ink.prod.soft(0.04) : .clear)
        .hairlineAbove()
        .accessibilityElement(children: .contain)
    }

    private func suggestedCard(_ suggestions: [MCPSuggestion], program: String, agent: String) -> some View {
        let everyProject = MCPEditor.scopes(program).first == .everyProject
        return VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Suggested", subtitle: "Well-known servers that fit what is in \(product.name)'s folder. None needs a token."
                       + (everyProject ? " \(agent) loads a server in every project." : " Each is added for this folder only."))
                .padding(Space.lg)
            ForEach(suggestions) { suggestion in
                HStack(alignment: .top, spacing: Space.md) {
                    Icon(suggestion.kind == .command ? .terminal : .globe, size: 13).foregroundStyle(Ink.text2)
                        .frame(width: 18).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Space.xs) {
                            Text(suggestion.title).kitType(.labelMedium, Ink.text)
                            if suggestion.signsIn { TagBadge("Signs in on first use", tone: .muted) }
                        }
                        Text(suggestion.why).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        Text(suggestion.target).kitType(.monoSmall, Ink.text3).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer(minLength: Space.sm)
                    Button("Add") { Task { await model.addSuggestedMCPServer(suggestion, to: product) } }
                        .buttonStyle(.kit(.secondary, compact: true))
                        .disabled(product.isDemo || model.mcpEditing)
                        .help("Run \(program) mcp add \(suggestion.name) in \(product.name)'s folder")
                        .accessibilityLabel("Add \(suggestion.title)")
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
                .hairlineAbove()
            }
        }
        .card()
    }

    private func addCard(program: String, agent: String) -> some View {
        let scopes = MCPEditor.scopes(program)
        return VStack(alignment: .leading, spacing: Space.md) {
            Text("Add a Server").kitType(.cardTitle)
            HStack(alignment: .top, spacing: Space.md) {
                LabeledField(label: "Name") {
                    KitField(placeholder: "memory", text: $name)
                }
                .frame(width: 180)
                LabeledField(label: kind == .command ? "Command" : "Address",
                             hint: kind == .command ? "The program and its arguments. Quotes group words; nothing else is shell syntax." : "https, or http on this Mac.") {
                    HStack(spacing: Space.sm) {
                        SegmentedPill(options: MCPAddKind.allCases.map { ($0, $0.title) }, selection: $kind, compact: true).fixedSize()
                        KitField(placeholder: kind == .command ? "npx -y @modelcontextprotocol/server-memory" : "https://example.com/mcp", text: $target)
                            .onSubmit(add)
                    }
                }
            }
            LabeledField(label: "Loads in", hint: scope.detail + (scope == .everyProject ? " \(agent) has no per-project list." : " Never in other projects.")) {
                SegmentedPill(options: scopes.map { ($0, $0.title) }, selection: $scope, compact: true).fixedSize()
            }
            HStack {
                Spacer()
                Button("Add Server") { add() }
                    .buttonStyle(.kit(.secondary, compact: true))
                    .disabled(product.isDemo || model.mcpEditing || !MCPEditor.isValidName(name.trimmingCharacters(in: .whitespaces))
                              || target.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Space.lg)
        .card()
        .disabled(product.isDemo)
    }

    private func add() {
        let wanted = (name, kind, target, scope)
        Task {
            if await model.addMCPServer(product, name: wanted.0, kind: wanted.1, target: wanted.2, scope: wanted.3) {
                name = ""
                target = ""
            }
        }
    }
}
