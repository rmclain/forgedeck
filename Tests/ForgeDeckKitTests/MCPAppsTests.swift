import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct MCPAppsTests {
    @Test func everyAppCanBeInstalledOrDownloadedAndIdsAreUnique() {
        #expect(Set(MCPApps.catalog.map(\.id)).count == MCPApps.catalog.count)
        for app in MCPApps.catalog {
            #expect(app.cask != nil || app.download != nil, "\(app.name) has no way to install")
            #expect(!app.appNames.isEmpty)
            #expect(app.homepage.hasPrefix("https://"))
            if let cask = app.cask { #expect(app.installCommand == ["brew", "install", "--cask", cask]) }
        }
        #expect(MCPApps.app("blender")?.setupCommand == ["uvx", "mcp-for-blender", "install-addon"])
        #expect(MCPApps.app("artcraft")?.cask == nil && MCPApps.app("artcraft")?.download?.contains("craft-launcher") == true)
    }

    @Test func anAppIsFoundInEitherApplicationsFolder() {
        let blender = MCPApps.app("blender")!
        let roots = MCPApps.roots(home: "/Users/me")
        #expect(MCPApps.location(blender, roots: roots) { _ in false } == nil)
        #expect(MCPApps.location(blender, roots: roots) { $0 == "/Users/me/Applications/Blender.app" } == "/Users/me/Applications/Blender.app")
        // Any one ArtCraft app counts for the launcher's entry.
        #expect(MCPApps.location(MCPApps.app("artcraft")!, roots: roots) { $0 == "/Applications/PdfCraft.app" } != nil)
    }

    @Test func installedAppsAddTheirServerToProductsTheyFit() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mcpapps-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("[gd_resource]".utf8).write(to: folder.appending(path: "project.godot"))
        let godotGame = MCPSuggestions.signals(folders: [folder.path], stack: [])
        #expect(godotGame.godot && godotGame.game)

        let servers = MCPApps.servers(installed: ["godot", "blender", "firefox"], signals: godotGame)
        #expect(servers.map(\.name) == ["blender", "godot"], "a game gets Blender and Godot, not the browser")
        #expect(MCPApps.servers(installed: [], signals: godotGame).isEmpty, "nothing for apps that are not installed")

        var web = MCPSuggestions.Signals()
        web.web = true
        web.hasCode = true
        let suggestions = MCPSuggestions.suggestions(web, robloxStudioInstalled: false,
                                                     apps: MCPApps.servers(installed: ["firefox", "chrome", "docker"], signals: web))
        #expect(suggestions.filter { $0.name == "chrome-devtools" }.count == 1, "a server the catalog already lists appears once")
        #expect(suggestions.contains { $0.name == "firefox-devtools" } && suggestions.contains { $0.name == "MCP_DOCKER" })
    }

    @Test func aUnityProjectGetsTheUnityCLIServerAndAssetApps() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mcpapps-unity-\(UUID())")
        try FileManager.default.createDirectory(at: folder.appending(path: "ProjectSettings"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("m_EditorVersion: 6000.6.8f1".utf8).write(to: folder.appending(path: "ProjectSettings/ProjectVersion.txt"))
        let unityGame = MCPSuggestions.signals(folders: [folder.path], stack: [])
        #expect(unityGame.unity && unityGame.game && !unityGame.godot)
        let servers = MCPApps.servers(installed: ["unity-hub", "godot", "hi3d", "mediaforge"], signals: unityGame)
        #expect(servers.map(\.name) == ["hi3d", "mediaforge", "unity"], "Unity gets its own server and the asset apps, not Godot's")
        #expect(servers.first { $0.name == "unity" }?.target == "unity mcp --tool-groups --cli-tools")
        #expect(servers.first { $0.name == "hi3d" }?.signsIn == true)
    }

    @Test func stackWordsMarkGamesAndDesignWork() {
        #expect(MCPSuggestions.signals(folders: [], stack: ["Phaser", "TypeScript"]).game)
        #expect(MCPSuggestions.signals(folders: [], stack: ["Video"]).design)
        #expect(!MCPSuggestions.signals(folders: [], stack: ["Next.js"]).game)
    }
}
