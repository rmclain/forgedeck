import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct AgentCatalogTests {
    let folders = ["/code/it's api"]
    let context = ["/Users/me/Library/Application Support/ForgeDeck/context/app"]
    let pointer = "Read /ctx/app/CONTEXT.md first."

    func command(_ program: String, message: String? = nil, model: String? = nil) -> [String] {
        AgentCatalog.command(program: URL(fileURLWithPath: "/bin/\(program)"), folders: folders, contextFolders: context, pointer: pointer, message: message, model: model, workingDirectory: "/code/app")
    }

    @Test func everyAgentGetsFoldersModelAndFirstMessageItsOwnWay() {
        #expect(command("claude", message: "Fix it.", model: "opus") ==
                ["/bin/claude", "--settings", AgentCatalog.readSettings(context)!, "--add-dir", "/code/it's api", "--model", "opus", "--append-system-prompt", pointer, "Fix it."])
        #expect(command("gemini", message: "Fix it.", model: "gemini-x") ==
                ["/bin/gemini", "--include-directories", context[0], "--include-directories", "/code/it's api", "--model", "gemini-x", "--prompt-interactive", "\(pointer) Fix it."])
        #expect(command("agy", model: "gemini-3.8-flash-low") ==
                ["/bin/agy", "--add-dir", context[0], "--add-dir", "/code/it's api", "--model", "gemini-3.8-flash-low", "--prompt-interactive", pointer])
        #expect(command("codex") == ["/bin/codex", pointer])
        #expect(command("opencode", model: "anthropic/claude") == ["/bin/opencode", "--model", "anthropic/claude", "--prompt", pointer, "/code/app"])
        #expect(command("unknown-agent") == ["/bin/unknown-agent"])
    }

    /// Claude Code asks to trust every --add-dir folder it has not opened as a project. The context folder is
    /// never opened as one, so it gets a read-only allow rule instead and the session starts without a prompt.
    @Test func claudeReadsTheContextFolderWithoutATrustPrompt() throws {
        let argv = command("claude")
        #expect(!argv.contains(context[0]))
        let settings = try #require(AgentCatalog.readSettings(context + ["/packs/"]))
        let json = try #require(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? [String: [String: [String]]])
        #expect(json == ["permissions": ["allow": ["Read(//Users/me/Library/Application Support/ForgeDeck/context/app/**)", "Read(//packs/**)"]]])
        #expect(!settings.contains("Edit") && !settings.contains("Write") && !settings.contains("Bash"))
        #expect(AgentCatalog.readSettings([]) == nil && AgentCatalog.readSettings(["relative"]) == nil)
        let bare = AgentCatalog.command(program: URL(fileURLWithPath: "/bin/claude"), folders: [], pointer: nil, message: nil, model: nil, workingDirectory: "/w")
        #expect(bare == ["/bin/claude"])
    }

    @Test func aBlankModelUsesTheAgentsDefault() {
        #expect(!command("claude", model: "  ").contains("--model"))
        var settings = AppSettings()
        settings.agentModels = ["agy": "gemini-4-argon-high", "claude": " "]
        #expect(settings.model(for: "agy") == "gemini-4-argon-high")
        #expect(settings.model(for: "claude") == nil)
        #expect(settings.model(for: "gemini") == nil)
    }

    @Test func settingsWrittenBeforeModelsExistedStillLoad() throws {
        var json = try JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(AppSettings())) as! [String: Any]
        json.removeValue(forKey: "agentModels")
        json.removeValue(forKey: "terminalPlacement")
        let settings = try JSONCoding.decoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(settings.agentModels == nil)
    }

    @Test func modelListsAreReadFromTheAgentWhenItHasOne() async {
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: "Fetching available models...\ngemini-4-argon-high\tGemini 4 Argon (High)\nclaude-opus-5-5-low\tClaude Opus 5.5 (Low)\n") }
        let agy = AgentCatalog.spec("agy")!
        if ExecutableLocator.find("agy") != nil {
            let models = await AgentCatalog.models(agy, runner: runner)
            #expect(models.map(\.id) == ["gemini-4-argon-high", "claude-opus-5-5-low"])
        }
        let claude = await AgentCatalog.models(AgentCatalog.spec("claude")!, runner: runner)
        #expect(claude.map(\.id) == ["opus", "sonnet", "haiku"])
    }

    @Test func grokGetsItsOwnFlagsAndItsModelListIsRead() {
        #expect(command("grok", message: "Fix it.", model: "grok-4.7") ==
                ["/bin/grok", "--add-dir", context[0], "--add-dir", "/code/it's api", "--model", "grok-4.7", "--rules", pointer, "Fix it."])
        #expect(AgentCatalog.accessFlags("grok", .ask).isEmpty)
        #expect(AgentCatalog.accessFlags("grok", .edits) == ["--permission-mode", "acceptEdits"])
        #expect(AgentCatalog.accessFlags("grok", .auto) == ["--permission-mode", "auto"])
        #expect(AgentCatalog.accessFlags("grok", .full) == ["--always-approve"])
        let listed = "You are not authenticated.\n\nDefault model: grok-4.7\n\nAvailable models:\n  - grok-4.6\n  * grok-4.7 (default)\n"
        #expect(AgentCatalog.parseModels(listed).map(\.id) == ["grok-4.6", "grok-4.7"])
    }

    /// macOS names a running grok after the binary its link points to.
    @Test func aRunningGrokIsRecognized() {
        #expect(SessionWatch.program(executable: "/bin/zsh", foreground: "agent-host-2.0.31-macos-aarch64") == "grok")
        #expect(SessionWatch.program(executable: "/Users/me/.local/bin/grok", foreground: nil) == "grok")
        #expect(SessionWatch.program(executable: "/bin/zsh", foreground: "vim") == nil)
    }

    @Test func theCatalogKnowsSixAgents() {
        #expect(AgentPrograms.known == ["claude", "codex", "opencode", "gemini", "agy", "grok"])
        #expect(AgentCatalog.name("agy") == "Antigravity (agy)")
        #expect(AgentCatalog.name("gemini") == "Gemini CLI")
    }
}

@Suite struct AgentModelOptionTests {
    @Test func aBlankOrSpacedModelMeansTheAgentsOwn() {
        #expect(AgentModelOption.clean("  ") == nil)
        #expect(AgentModelOption.clean(nil) == nil)
        #expect(AgentModelOption.clean("rm -rf") == nil)
        #expect(AgentModelOption.clean(" opus ") == "opus")
    }

    @Test func menusOfferSuggestionsAndKeepTheChosenModel() throws {
        let claude = try #require(AgentCatalog.spec("claude"))
        #expect(AgentModelOption.options(claude, listed: nil, current: nil).map(\.id) == ["opus", "sonnet", "haiku"])
        #expect(AgentModelOption.options(claude, listed: nil, current: "claude-opus-5-5").first?.id == "claude-opus-5-5")
        let listed = [AgentModelOption(id: "m1", name: "Model One")]
        #expect(AgentModelOption.options(claude, listed: listed, current: "m1") == listed)
    }

    @Test func aPickedModelGoesOnTheCommandLine() {
        let argv = AgentCatalog.command(program: URL(fileURLWithPath: "/usr/local/bin/codex"), folders: [], pointer: nil, message: nil,
                                        model: "gpt-5-codex", workingDirectory: "/tmp")
        #expect(argv.contains("--model") && argv.last == "gpt-5-codex")
    }
}
