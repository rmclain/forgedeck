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
