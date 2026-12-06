import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct MCPEditorTests {
    let folder = "/Users/me/Projects/acme"

    @Test func claudeSessionsLoadEveryProjectThisFolderTheRepositoryAndPlugins() {
        let entries = [
            MCPServerEntry(name: "global", client: .claudeCode, transport: .stdio, program: "npx"),
            MCPServerEntry(name: "here", client: .claudeCode, projectPath: folder + "/", transport: .http, host: "localhost:3000"),
            MCPServerEntry(name: "elsewhere", client: .claudeCode, projectPath: "/Users/me/Projects/other", transport: .stdio),
            MCPServerEntry(name: "shared", client: .repository, projectPath: folder, transport: .stdio),
            MCPServerEntry(name: "tools", client: .claudePlugin, plugin: "net-tools", transport: .stdio),
            MCPServerEntry(name: "desktop", client: .claudeDesktop, transport: .stdio),
            MCPServerEntry(name: "cx", client: .codex, transport: .stdio),
        ]
        let claude = MCPEditor.servers(program: "claude", checkout: folder, entries: entries)
        #expect(claude.map(\.entry.name) == ["here", "shared", "global", "tools"])
        #expect(claude.map(\.scope) == [.folder, .repository, .everyProject, nil])
        #expect(claude.last?.isRemovable == false)
        #expect(MCPEditor.servers(program: "codex", checkout: folder, entries: entries).map(\.entry.name) == ["cx"])
    }

    @Test func addBuildsTheAgentsOwnCommand() throws {
        #expect(try MCPEditor.addArguments(program: "claude", name: "memory", kind: .command, target: "npx -y '@scope/server memory'", scope: .folder)
                == ["mcp", "add", "-s", "local", "memory", "--", "npx", "-y", "@scope/server memory"])
        #expect(try MCPEditor.addArguments(program: "claude", name: "docs", kind: .url, target: "https://example.com/mcp", scope: .repository)
                == ["mcp", "add", "-s", "project", "-t", "http", "docs", "https://example.com/mcp"])
    }

    @Test func addOnlyEverSetsUpAServerForOneProject() {
        #expect(MCPEditor.scopes("claude") == [.folder, .repository])
        #expect(MCPEditor.scopes("codex").isEmpty)
        #expect(throws: MCPEditor.Problem.scope) {
            try MCPEditor.addArguments(program: "claude", name: "docs", kind: .url, target: "https://example.com/mcp", scope: .everyProject)
        }
        #expect(throws: MCPEditor.Problem.scope) {
            try MCPEditor.addArguments(program: "codex", name: "docs", kind: .url, target: "https://example.com/mcp", scope: .everyProject)
        }
    }

    @Test func antigravityShowsItsOneListAndPluginsAndAddsWithItsOwnCommand() throws {
        let entries = [
            MCPServerEntry(name: "studio", client: .antigravity, transport: .stdio),
            MCPServerEntry(name: "bundled", client: .antigravity, plugin: "kit", transport: .stdio),
            MCPServerEntry(name: "claude-only", client: .claudeCode, transport: .stdio),
        ]
        let agy = MCPEditor.servers(program: "agy", checkout: folder, entries: entries)
        #expect(agy.map(\.entry.name) == ["studio", "bundled"])
        #expect(agy.map(\.scope) == [.everyProject, nil])
        #expect(MCPEditor.scopes("agy") == [.everyProject])
        #expect(try MCPEditor.addArguments(program: "agy", name: "fs", kind: .command, target: "npx -y @scope/fs /work", scope: .everyProject)
                == ["mcp", "add", "fs", "--", "npx", "-y", "@scope/fs", "/work"])
        #expect(try MCPEditor.addArguments(program: "agy", name: "docs", kind: .url, target: "https://example.com/mcp", scope: .everyProject)
                == ["mcp", "add", "-t", "http", "docs", "https://example.com/mcp"])
        #expect(try MCPEditor.removeArguments(program: "agy", server: agy[0]) == ["mcp", "remove", "studio"])
        #expect(throws: MCPEditor.Problem.scope) { try MCPEditor.addArguments(program: "agy", name: "a", kind: .command, target: "x", scope: .folder) }
    }

    @Test func antigravityConfigIsReadFromItsConfigFolderAndPlugins() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appending(path: ".gemini/config")
        try FileManager.default.createDirectory(at: config.appending(path: "plugins/kit"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"studio":{"command":"/Applications/X.app/StudioMCP"},"docs":{"serverUrl":"https://docs.example/mcp","headers":{"Authorization":"Bearer s3cret"}}}}"#.utf8)
            .write(to: config.appending(path: "mcp_config.json"))
        try Data(#"{"mcpServers":{"bundled":{"command":"npx","args":["-y","kit-mcp"]}}}"#.utf8).write(to: config.appending(path: "plugins/kit/mcp_config.json"))
        let entries = MCPInventory.configured(home: home).filter { $0.client == .antigravity }
        #expect(entries.map(\.name) == ["docs", "studio", "bundled"])
        #expect(entries.first?.host == "docs.example")
        #expect(entries.last?.plugin == "kit")
    }

    @Test func suggestionsFitTheFolderAndSkipWhatIsLoaded() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sugg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"dependencies":{"next":"15","stripe":"17"},"devDependencies":{"@sentry/nextjs":"9"}}"#.utf8).write(to: folder.appending(path: "package.json"))
        let signals = MCPSuggestions.signals(folders: [folder.path], stack: [])
        #expect(signals.web && signals.stripe && signals.sentry && !signals.apple && !signals.supabase)
        let all = MCPSuggestions.suggestions(signals, robloxStudioInstalled: true)
        #expect(all.map(\.name) == ["playwright", "chrome-devtools", "stripe", "sentry", "context7"])
        let loaded = [MCPServerEntry(name: "browser", client: .claudeCode, transport: .stdio, program: "npx", package: "@playwright/mcp@0.0.40"),
                      MCPServerEntry(name: "pay", client: .claudeCode, transport: .http, host: "mcp.stripe.com")]
        #expect(MCPSuggestions.available(all, program: "claude", loaded: loaded).map(\.name) == ["chrome-devtools", "sentry", "context7"])
        // Antigravity gets the ones that need no browser sign-in; Codex gets none, because nothing is added for it.
        #expect(MCPSuggestions.available(all, program: "agy", loaded: []).map(\.name) == ["playwright", "chrome-devtools", "context7"])
        #expect(MCPSuggestions.available(all, program: "codex", loaded: []).isEmpty)
        #expect(MCPSuggestions.suggestions(MCPSuggestions.signals(folders: [], stack: ["Swift", "Roblox"]), robloxStudioInstalled: false).map(\.name) == ["XcodeBuildMCP"])
    }

    @Test func addRefusesBadNamesAddressesAndSecrets() {
        #expect(throws: MCPEditor.Problem.name) { try MCPEditor.addArguments(program: "claude", name: "bad name", kind: .command, target: "x", scope: .folder) }
        #expect(throws: MCPEditor.Problem.scope) { try MCPEditor.addArguments(program: "codex", name: "a", kind: .command, target: "x", scope: .folder) }
        #expect(throws: MCPEditor.Problem.emptyCommand) { try MCPEditor.addArguments(program: "claude", name: "a", kind: .command, target: "  ", scope: .folder) }
        #expect(throws: MCPEditor.Problem.looksSecret) {
            try MCPEditor.addArguments(program: "claude", name: "a", kind: .command, target: "server --token ghp_abcdefghijklmnopqrstuvwxyz0123456789", scope: .folder)
        }
        #expect(throws: MCPEditor.Problem.looksSecret) { try MCPEditor.addArguments(program: "claude", name: "a", kind: .url, target: "https://x.example/mcp?key=1", scope: .folder) }
        #expect(throws: (any Error).self) { try MCPEditor.addArguments(program: "claude", name: "a", kind: .url, target: "http://example.com/mcp", scope: .folder) }
        #expect(throws: (any Error).self) { try MCPEditor.addArguments(program: "opencode", name: "a", kind: .command, target: "x", scope: .everyProject) }
    }

    @Test func removeUsesTheScopeTheServerIsIn() throws {
        let local = MCPSessionServer(entry: MCPServerEntry(name: "here", client: .claudeCode, projectPath: folder, transport: .stdio), scope: .folder)
        #expect(try MCPEditor.removeArguments(program: "claude", server: local) == ["mcp", "remove", "-s", "local", "here"])
        let plugin = MCPSessionServer(entry: MCPServerEntry(name: "p", client: .claudePlugin, plugin: "x", transport: .stdio), scope: nil)
        #expect(throws: MCPEditor.Problem.scope) { try MCPEditor.removeArguments(program: "claude", server: plugin) }
    }

    @Test func splitGroupsQuotedWords() {
        #expect(MCPEditor.split(#"node "/path with space/server.js" --flag ''"#) == ["node", "/path with space/server.js", "--flag", ""])
    }
}
