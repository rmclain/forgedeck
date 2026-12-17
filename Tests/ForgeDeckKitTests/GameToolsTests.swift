import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct GameToolsTests {
    @Test func theGameAssetToolsOnlyReadAndInstallWithHomebrewOrNpx() throws {
        let tools = Toolbox.catalog.filter { $0.category == .gameAssets }
        #expect(Set(tools.map(\.id)) == ["oxipng", "gdtoolkit", "gltf-transform"])
        for tool in tools {
            #expect(tool.actions.allSatisfy { $0.safety == .readOnly && $0.arguments.contains("{path}") }, "\(tool.id) changes nothing")
            #expect(tool.executable != nil || tool.npxPackage != nil)
            #expect(tool.agentHint != nil)
        }
        let oxipng = try #require(tools.first { $0.id == "oxipng" })
        #expect(oxipng.actions.first?.arguments.contains("--dry-run") == true, "never rewrites the images")
        let gdformat = try #require(tools.first { $0.id == "gdtoolkit" }?.actions.first { $0.program == "gdformat" })
        #expect(gdformat.arguments.contains("--check"))
        #expect(ToolCategory.allCases.last == .usage)
    }

    @Test func asepritesServerIsPinnedAndAddsWithoutLookingLikeASecret() throws {
        let app = try #require(MCPApps.app("aseprite"))
        let server = try #require(app.server)
        #expect(app.fits.contains(.games) && app.download != nil)
        #expect(server.target.contains("aseprite-mcp@") && server.target.contains("ASEPRITE_PATH="), "a pinned commit and Aseprite's own binary")
        let arguments = try MCPEditor.addArguments(program: "claude", name: server.name, kind: server.kind, target: server.target, scope: .folder)
        #expect(arguments.suffix(MCPEditor.split(server.target).count) == ArraySlice(MCPEditor.split(server.target)))
        #expect(arguments.contains("env") && arguments.contains("-m") && arguments.last == "aseprite_mcp")
        var game = MCPSuggestions.Signals()
        game.game = true
        #expect(MCPApps.servers(installed: ["aseprite"], signals: game).map(\.name) == ["aseprite"])
    }

    @Test func aGodotGameHasItsOwnKit() throws {
        let kit = try #require(StarterKit.find("godot-game"))
        #expect(kit.category == .games && kit.stack.contains("Godot"))
        #expect(kit.skills.contains { $0.plugin == "godot-prompter" && $0.marketplace == "jame581/GodotPrompter" })
        #expect(kit.skills.filter { $0.repo == "htdt/godogen" }.map(\.name) == ["engine-guide", "asset-gen"])
        #expect(kit.prompt.contains("--headless") && kit.prompt.contains("gut_cmdln.gd"))
        // An idea that names Godot, with another game kit picked, is pointed at this one.
        #expect(StarterKit.find("unity-game")?.platformMismatch(in: "A cozy farming game in Godot")?.id == "godot-game")
        #expect(kit.platformMismatch(in: "A platformer in GDScript") == nil)
        #expect(AgentSkills.catalog.contains { $0.id == "htdt/godogen" })
    }

    @Test func theRobloxKitTestsWithoutStudioAndKeepsAssetsInGit() throws {
        let kit = try #require(StarterKit.find("roblox-game"))
        #expect(kit.prompt.contains("rocale-cli run") && kit.prompt.contains("ROBLOX_API_KEY"))
        #expect(kit.prompt.contains("never write it to a file"), "the Open Cloud key stays out of the repository")
        #expect(kit.prompt.contains("asphalt sync debug") && kit.prompt.contains("ask me before `asphalt sync` uploads"))
        #expect(["Roblox/jest-roblox", "Roblox/rocale-cli", "jackTabsCode/asphalt"].allSatisfy { repo in kit.references.contains { $0.repo == repo } })
        #expect(StarterKit.find("unity-game")?.prompt.contains("`unity mcp`") == true)
    }
}
