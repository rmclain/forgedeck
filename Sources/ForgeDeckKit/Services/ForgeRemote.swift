import Foundation

// Forge Remote: Claude Code's Remote Control server, started by ForgeDeck in a workspace of its own.
// Each session started from the Claude app or claude.ai/code starts there with empty context and a short
// briefing. The forgedeck skill tells it where to find a product and which context the task needs.
// Nothing here talks to the network: the agent does, under the person's own Claude account.

public struct ForgeRemoteSettings: Codable, Hashable, Sendable {
    /// Permission modes offered in Settings. Modes that skip every question are left out on purpose.
    public enum Mode: String, CaseIterable, Sendable {
        case ask = "default", acceptEdits, plan, auto

        public var title: String {
            switch self {
            case .ask: "Ask before every change"
            case .acceptEdits: "Edit files without asking"
            case .plan: "Plan only, change nothing"
            case .auto: "Auto (Claude decides what is safe)"
            }
        }
    }

    public var enabled = false
    /// What every session's name starts with in the Claude app.
    public var name = "Forge Session"
    public var permissionMode = Mode.ask.rawValue
    /// Hold off idle sleep while the server runs. Closing the lid still sleeps the Mac.
    public var keepAwake = true

    public init() {}

    public var mode: Mode { Mode(rawValue: permissionMode) ?? .ask }

    enum CodingKeys: String, CodingKey { case enabled, name, permissionMode, keepAwake }

    /// Every key is optional, so settings written by an older or newer build still load.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Forge Session"
        permissionMode = try c.decodeIfPresent(String.self, forKey: .permissionMode) ?? Mode.ask.rawValue
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? true
    }
}

public enum ForgeRemote {
    /// The agent that has a Remote Control server. Other agents have no equivalent to start.
    public static let program = "claude"

    public static func supports(_ program: String) -> Bool { program == Self.program }

    /// A Remote Control server still serving the workspace that ForgeDeck does not hold: one left from the last
    /// time ForgeDeck ran, or one that is still shutting down after a restart. Claude Code allows one per folder.
    public static func leftoverServers(in workspace: ForgeRemoteWorkspace, except kept: Set<pid_t> = []) -> [pid_t] {
        ProcessInspector.processes(running: [program, "remote-control"], in: workspace.folder.path).filter { !kept.contains($0) }
    }

    /// The products a remote session may work on: real, not archived, with a folder on this Mac.
    public static func products(in portfolio: Portfolio) -> [Product] {
        portfolio.products.filter { !$0.isDemo && $0.lifecycle != .archived && $0.hasLocal }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The session name prefix, trimmed to something the app shows well.
    public static func sessionName(_ settings: ForgeRemoteSettings) -> String {
        let trimmed = settings.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = String(trimmed.filter { !$0.isNewline && $0 != "\0" }.prefix(60))
        return clean.isEmpty ? "Forge Session" : clean
    }

    /// `claude remote-control …`: a server whose sessions all start in the workspace. An argument array, no shell.
    /// No session is made ahead of time: one made at start would live as long as the server and pile up context,
    /// so every session is one the person starts in the Claude app, and it starts clean.
    public static func command(program: URL, settings: ForgeRemoteSettings) -> [String] {
        [program.path, "remote-control",
         "--no-create-session-in-dir",
         "--remote-control-session-name-prefix", sessionName(settings),
         "--permission-mode", settings.mode.rawValue,
         "--spawn", "same-dir"]
    }
}

/// The folder remote sessions start in: a short CLAUDE.md, .claude/settings.json (folder access), and the forgedeck skill.
public struct ForgeRemoteWorkspace: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }
    public init(store: StoreLocation) { folder = store.directory.appending(path: "remote", directoryHint: .isDirectory) }

    public var briefingFile: URL { folder.appending(path: "CLAUDE.md") }
    public var settingsFile: URL { folder.appending(path: ".claude/settings.json") }
    public var mcpConfigFile: URL { folder.appending(path: ".mcp.json") }
    public var skillsFolder: URL { folder.appending(path: ".claude/skills", directoryHint: .isDirectory) }

    /// Writes briefing, settings, .mcp.json (built-in ForgeDeck MCP server), and the forgedeck skill.
    /// Returns true when any file changed, so a caller can tell the person.
    @discardableResult
    public func write(portfolio: Portfolio, context: ContextLocation, cli: String?, machine: String = Host.current().localizedName ?? "this Mac",
                      now: Date = .now) throws -> Bool {
        try FileManager.default.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let cliPath = cli ?? Brand.cliName
        let briefing = Self.briefing(portfolio: portfolio, context: context, cli: cli, machine: machine)
        let settings = try Self.settings(portfolio: portfolio, context: context, cli: cliPath)
        let mcpConfig = try Self.mcpConfig(cli: cliPath)
        var changed = false
        for (url, data) in [(briefingFile, Data(briefing.utf8)), (settingsFile, settings), (mcpConfigFile, mcpConfig)] where (try? Data(contentsOf: url)) != data {
            try data.write(to: url, options: .atomic)
            changed = true
        }
        if try ForgeDeckSkill.install(in: skillsFolder, cli: cliPath) { changed = true }
        return changed
    }

    /// Project-level `.mcp.json` registering ForgeDeck's built-in stdio MCP server for remote sessions.
    public static func mcpConfig(cli: String = Brand.cliName) throws -> Data {
        let object: [String: Any] = [
            "mcpServers": [
                ForgeDeckMCPServer.serverName: [
                    "command": cli,
                    "args": ["mcp-server"],
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    /// Claude Code project settings: every product folder and the context folder become working directories, and the
    /// read-only `forgedeck` commands run without asking (a session on a phone otherwise stops at its first lookup).
    public static func settings(portfolio: Portfolio, context: ContextLocation, cli: String = Brand.cliName) throws -> Data {
        var folders = ForgeRemote.products(in: portfolio).flatMap { $0.checkouts.map(\.path) }
        folders.append(context.root.path)
        var seen = Set<String>()
        let unique = folders.filter { !$0.isEmpty && seen.insert($0).inserted }
        let object: [String: Any] = ["permissions": ["additionalDirectories": unique, "allow": ForgeDeckSkill.allowRules(cli: cli)]]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    /// The few lines every remote session loads at start. Everything else comes from the forgedeck skill, on demand.
    public static func briefing(portfolio: Portfolio, context: ContextLocation, cli: String?, machine: String) -> String {
        let count = ForgeRemote.products(in: portfolio).count
        return """
        # Forge Session

        A remote Claude Code session on \(cell(machine)), started by \(Brand.name). The person is probably on their phone: keep replies short.

        - Read nothing until the person asks for something. Then use the `\(ForgeDeckSkill.name)` skill to find the product \
        (\(count) on this Mac) and only the context that task needs.
        - `/products` lists them, numbered. `/product <number or name>` loads one and keeps the session on it. When the person \
        names a product in other words, run `\(cli.map { $0.contains(" ") ? "\"\($0)\"" : $0 } ?? Brand.cliName) find <their words>`; if several fit, ask which.
        - One product per session. If the person asks for another, suggest a new session in the Claude app (it starts clean) \
        or `/clear`. If they go on here anyway, treat earlier work as belonging to the other product.
        - "What needs me?": the skill's "When the person is away" steps.
        - Do no project work in this folder. Never deploy, push, publish, or change remote data unless asked in this session.

        """
    }

    private static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
    }
}
