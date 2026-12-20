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

    @Test func unrealsOwnMCPServerIsOfferedToUnrealProjects() throws {
        #expect(MCPApps.app("aseprite") == nil)
        let app = try #require(MCPApps.app("unreal"))
        let server = try #require(app.server)
        #expect(app.cask == "epic-games" && app.appNames == ["Epic Games Launcher"] && app.fits == [.unreal])
        #expect(server.kind == .url && server.target == "http://127.0.0.1:8000/mcp" && !server.signsIn, "Epic's loopback address, no sign-in")
        let arguments = try MCPEditor.addArguments(program: "claude", name: server.name, kind: server.kind, target: server.target, scope: .folder)
        #expect(arguments.suffix(3) == ["http", "unreal-mcp", "http://127.0.0.1:8000/mcp"])
        #expect(try MCPEditor.addArguments(program: "agy", name: server.name, kind: server.kind, target: server.target, scope: .everyProject).last == server.target)

        let folder = FileManager.default.temporaryDirectory.appending(path: "unreal-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("{}".utf8).write(to: folder.appending(path: "Shooter.uproject"))
        let unreal = MCPSuggestions.signals(folders: [folder.path], stack: [])
        #expect(unreal.unreal && unreal.game)
        #expect(MCPApps.servers(installed: ["unreal", "unity-hub", "godot"], signals: unreal).map(\.name) == ["unreal-mcp"], "not Unity's or Godot's")
        #expect(MCPSuggestions.signals(folders: [], stack: ["Unreal Engine", "C++"]).unreal)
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

    @Test func anUnrealGameHasItsOwnKit() throws {
        let kit = try #require(StarterKit.find("unreal-game"))
        #expect(kit.category == .games && kit.stack.contains("Unreal Engine"))
        #expect(kit.skills.filter { $0.repo == "gamedev-skills/awesome-gamedev-agent-skills" }.map(\.name).prefix(4)
            == ["unreal-cpp-gameplay", "unreal-blueprints", "unreal-enhanced-input", "unreal-packaging"])
        // It plays the slice through Unreal's own MCP server, the one the MCP tab offers Unreal projects.
        #expect(kit.prompt.contains("Unreal MCP") && kit.prompt.contains("RunUAT BuildCookRun") && kit.prompt.contains("-nullrhi"))
        #expect(MCPApps.app("unreal")?.server?.name == "unreal-mcp")
        #expect(StarterKit.find("godot-game")?.platformMismatch(in: "A racing game in Unreal Engine 5")?.id == "unreal-game")
        #expect(kit.platformMismatch(in: "A UE5 shooter") == nil)
    }

    @Test func aThreeJSGameHasItsOwnKit() throws {
        let kit = try #require(StarterKit.find("threejs-game"))
        #expect(kit.category == .games && kit.stack.contains("three.js"))
        #expect(kit.skills.contains { $0.repo == "htdt/godogen" && $0.name == "engine-guide" })
        #expect(kit.skills.filter { $0.repo == "CloudAI-X/threejs-skills" }.count == 7)
        #expect(kit.skills.contains { $0.plugin == "playwright" })
        #expect(kit.prompt.contains("camera-controls") && kit.references.contains { $0.repo == "yomotsu/camera-controls" })
        #expect(StarterKit.find("phaser-game")?.platformMismatch(in: "A 3D kart racer in three.js")?.id == "threejs-game")
        #expect(kit.platformMismatch(in: "A threejs flight game") == nil)
    }

    @Test func theEngineKitsOfferProceduralGeneration() {
        for id in ["unity-game", "unreal-game", "godot-game", "threejs-game"] {
            let kit = StarterKit.find(id)
            #expect(kit?.skills.contains { $0.name == "procedural-gen" } == true, "\(id)")
            #expect(kit?.references.contains { $0.repo == "mxgmn/WaveFunctionCollapse" } == true, "\(id)")
        }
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
