import Foundation

// The MCP tab: which MCP servers the product's agent loads when its next session starts, and adding or removing one.
// ForgeDeck never writes an agent's config file itself. It runs the agent's own `claude mcp add|remove` or
// `codex mcp add|remove` in the product's folder, with an argument array, so the agent stays the only writer of
// ~/.claude.json, .mcp.json, and ~/.codex/config.toml. A running session keeps the servers it started with.
//
// Nothing here takes a token: a command or address that looks like it holds a secret is refused, because the
// argument list is visible to other processes. Servers that need one are added in the agent's own terminal.

/// Where a server is set up, which decides which sessions load it.
public enum MCPScope: String, Sendable, Hashable, CaseIterable, Identifiable {
    /// Claude Code local scope: this folder only, private to this Mac.
    case folder
    /// The repository's .mcp.json: shared with everyone who clones it.
    case repository
    /// Every project this agent opens.
    case everyProject

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .folder: "This folder"
        case .repository: "Repository .mcp.json"
        case .everyProject: "Every project"
        }
    }

    public var detail: String {
        switch self {
        case .folder: "Only sessions in this folder, on this Mac."
        case .repository: "Written to .mcp.json in the repository, so everyone who clones it gets it. Claude Code asks once before using it."
        case .everyProject: "Every session of this agent, in any folder."
        }
    }

    /// The `-s` value `claude mcp` takes.
    var claudeScope: String {
        switch self {
        case .folder: "local"
        case .repository: "project"
        case .everyProject: "user"
        }
    }
}

public enum MCPAddKind: String, Sendable, Hashable, CaseIterable, Identifiable {
    /// A program the agent starts.
    case command
    /// A streamable HTTP address.
    case url

    public var id: String { rawValue }
    public var title: String { self == .command ? "Command" : "URL" }
}

/// One server the next session will load, and whether the tab can remove it.
public struct MCPSessionServer: Sendable, Hashable, Identifiable {
    public var entry: MCPServerEntry
    /// nil for a plugin's server, which the plugin owns.
    public var scope: MCPScope?

    public var id: String { entry.id }
    public var isRemovable: Bool { scope != nil }

    public var whereTitle: String {
        if let plugin = entry.plugin { return "Plugin \(plugin)" }
        return scope?.title ?? entry.whereTitle
    }
}

public enum MCPEditor {
    public enum Problem: Error, Equatable, CustomStringConvertible {
        case unsupportedAgent(String)
        case name
        case emptyCommand
        case badURL(String)
        case looksSecret
        case scope

        public var description: String {
            switch self {
            case .unsupportedAgent(let agent): "\(agent) is not supported here. The MCP tab works with Claude Code, Codex, and Antigravity."
            case .name: "Use a name of letters, digits, - or _, up to 64 characters."
            case .emptyCommand: "Type the command that starts the server, like npx -y @modelcontextprotocol/server-memory."
            case .badURL(let reason): "That address cannot be used: \(reason)."
            case .looksSecret: "That looks like it holds a token or key. Add servers that need one in the agent's own terminal, for example claude mcp add … -e KEY=…, so the value never passes through \(Brand.name)."
            case .scope: "This agent cannot set up a server for that scope."
            }
        }
    }

    /// Agents whose servers the tab can show and change.
    public static func supports(_ program: String) -> Bool { ["claude", "codex", "agy"].contains(program) }

    /// Scopes ForgeDeck adds a server in, narrowest first. Per-project ones where the agent has them: Claude Code never
    /// gets a server for every project from here. Codex keeps one config for every project, so nothing is added for it;
    /// a server already in that config is still shown and can be removed. Antigravity has only its one list, and the
    /// person asked to add servers for it, so it gets that scope and the tab says each server loads in every project.
    public static func scopes(_ program: String) -> [MCPScope] {
        switch program {
        case "codex": []
        case "agy": [.everyProject]
        default: [.folder, .repository]
        }
    }

    /// The servers a session of `program` started in `checkout` loads: the agent's own config for every project and for this
    /// folder, the repository's .mcp.json, and its plugins. Sorted by scope, then name.
    public static func servers(program: String, checkout: String, entries: [MCPServerEntry]) -> [MCPSessionServer] {
        let folder = normalize(checkout)
        var servers: [MCPSessionServer] = []
        for entry in entries {
            switch (program, entry.client) {
            case ("claude", .claudeCode):
                if entry.projectPath == nil { servers.append(MCPSessionServer(entry: entry, scope: .everyProject)) }
                else if normalize(entry.projectPath!) == folder { servers.append(MCPSessionServer(entry: entry, scope: .folder)) }
            case ("claude", .repository) where entry.projectPath.map(normalize) == folder:
                servers.append(MCPSessionServer(entry: entry, scope: .repository))
            case ("claude", .claudePlugin):
                servers.append(MCPSessionServer(entry: entry, scope: nil))
            case ("codex", .codex):
                servers.append(MCPSessionServer(entry: entry, scope: .everyProject))
            case ("agy", .antigravity):
                // A plugin's server belongs to the plugin, like Claude Code's.
                servers.append(MCPSessionServer(entry: entry, scope: entry.plugin == nil ? .everyProject : nil))
            default:
                continue
            }
        }
        let order: [MCPScope?] = [.folder, .repository, .everyProject, nil]
        return servers.sorted {
            let a = order.firstIndex(of: $0.scope) ?? 0, b = order.firstIndex(of: $1.scope) ?? 0
            return a != b ? a < b : $0.entry.name.localizedCaseInsensitiveCompare($1.entry.name) == .orderedAscending
        }
    }

    static func normalize(_ path: String) -> String {
        var path = (path as NSString).standardizingPath
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Splits a typed command into arguments. Single and double quotes group words; there is no other shell syntax.
    public static func split(_ line: String) -> [String] {
        var words: [String] = [], current = "", quote: Character?, inWord = false
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
            } else {
                current.append(character)
                inWord = true
            }
        }
        if inWord { words.append(current) }
        return words
    }

    /// The arguments after the agent's program that add the server. Validated first; nothing runs when it throws.
    public static func addArguments(program: String, name: String, kind: MCPAddKind, target: String, scope: MCPScope) throws -> [String] {
        guard supports(program) else { throw Problem.unsupportedAgent(program) }
        guard scopes(program).contains(scope) else { throw Problem.scope }
        let name = name.trimmingCharacters(in: .whitespaces)
        guard isValidName(name) else { throw Problem.name }
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Redactor().redact(target) == target else { throw Problem.looksSecret }
        switch kind {
        case .command:
            let words = split(target)
            guard !words.isEmpty else { throw Problem.emptyCommand }
            switch program {
            case "codex", "agy": return ["mcp", "add", name, "--"] + words
            default: return ["mcp", "add", "-s", scope.claudeScope, name, "--"] + words
            }
        case .url:
            let url: URL
            do { url = try URLPolicy.validate(target) } catch { throw Problem.badURL("\(error)") }
            // A query string is where providers put tokens; keep it out of the argument list.
            guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.query == nil else { throw Problem.looksSecret }
            switch program {
            case "codex": return ["mcp", "add", name, "--url", url.absoluteString]
            // agy takes its flags before the name.
            case "agy": return ["mcp", "add", "-t", "http", name, url.absoluteString]
            default: return ["mcp", "add", "-s", scope.claudeScope, "-t", "http", name, url.absoluteString]
            }
        }
    }

    /// The arguments that remove a server from the scope it is in.
    public static func removeArguments(program: String, server: MCPSessionServer) throws -> [String] {
        guard supports(program) else { throw Problem.unsupportedAgent(program) }
        // Removing works in every scope, including the every-project one ForgeDeck no longer adds to.
        guard let scope = server.scope else { throw Problem.scope }
        return program == "claude" ? ["mcp", "remove", "-s", scope.claudeScope, server.entry.name]
                                   : ["mcp", "remove", server.entry.name]
    }
}
