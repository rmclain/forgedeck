import Foundation

// Desktop apps an agent can drive or that host agents, for people getting a project started: a 3D tool, a browser, a
// design tool, a game engine. ForgeDeck finds them in Applications, installs one with Homebrew when asked (in a terminal,
// where a cask may ask for the Mac password), or opens its download page. An installed app's MCP server then shows up in
// a product's MCP tab, where the product it fits gets it. Nothing installs on its own.

public enum AppCategory: String, CaseIterable, Sendable {
    case agents, browsers, design, threeD, games, dev

    public var title: String {
        switch self {
        case .agents: "Agent apps"
        case .browsers: "Browsers"
        case .design: "Design and media"
        case .threeD: "3D"
        case .games: "Game engines"
        case .dev: "Development"
        }
    }
}

/// What kind of product an app's MCP server helps, read from the product's folders and stack.
public enum AppFit: String, Sendable {
    case any, web, apple, games, godot, roblox, design
}

public struct MCPApp: Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var category: AppCategory
    public var summary: String
    public var homepage: String
    /// Bundle names to look for in /Applications and ~/Applications. Any one counts.
    public var appNames: [String]
    /// The Homebrew cask. nil when the app installs from its own page.
    public var cask: String?
    /// Where to get it when there is no cask.
    public var download: String?
    /// Its MCP server, added from a product's MCP tab once the app is installed.
    public var server: MCPSuggestion?
    /// What to do once, in the app or a terminal, before the server answers. Shown on the card.
    public var setup: String?
    /// A one-time setup command, run in a terminal from the card: an add-on install, say.
    public var setupCommand: [String]?
    public var fits: [AppFit]

    public static func == (a: MCPApp, b: MCPApp) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var installCommand: [String]? { cask.map { ["brew", "install", "--cask", $0] } }
}

public enum MCPApps {
    /// ArtCraft's apps, installed and kept up to date by its launcher.
    public static let craftApps = ["PhotoCraft", "VectorCraft", "FilmCraft", "LightCraft", "PdfCraft", "EffectCraft", "AniCraft", "DesignCraft",
                                   "FigCraft", "TextureCraft", "MaterialCraft", "SoundCraft", "WordCraft", "DeckCraft", "CADCraft", "GridCraft",
                                   "Craft Anything"]

    public static let catalog: [MCPApp] = [
        MCPApp(id: "claude-desktop", name: "Claude", category: .agents,
               summary: "Anthropic's desktop app. It runs MCP servers too, so these apps work from a chat as well as from Claude Code.",
               homepage: "https://claude.ai/download", appNames: ["Claude"], cask: "claude", fits: [.any]),
        MCPApp(id: "lm-studio", name: "LM Studio", category: .agents,
               summary: "Runs open models on this Mac, offline, and connects them to MCP servers. Good for private or free experiments.",
               homepage: "https://lmstudio.ai", appNames: ["LM Studio"], cask: "lm-studio", fits: [.any]),
        MCPApp(id: "firefox", name: "Firefox", category: .browsers,
               summary: "Mozilla's browser. Its DevTools MCP server lets an agent open pages, read the console and network, and click through a site.",
               homepage: "https://www.firefox.com", appNames: ["Firefox", "Firefox Developer Edition", "Firefox Nightly"], cask: "firefox",
               server: MCPSuggestion(name: "firefox-devtools", title: "Firefox DevTools", why: "Drives Firefox: opens pages, reads the console and network, takes screenshots",
                                     kind: .command, target: "npx -y @mozilla/firefox-devtools-mcp@latest", signsIn: false),
               fits: [.web]),
        MCPApp(id: "chrome", name: "Google Chrome", category: .browsers,
               summary: "The Chrome DevTools MCP server reads the console, network requests, and performance of a page in Chrome.",
               homepage: "https://www.google.com/chrome/", appNames: ["Google Chrome"], cask: "google-chrome",
               server: MCPSuggestions.devtools, fits: [.web]),
        MCPApp(id: "figma", name: "Figma", category: .design,
               summary: "Design and prototypes. The desktop app's MCP server gives an agent the selected frame's layout, styles, and components to build from.",
               homepage: "https://www.figma.com/downloads/", appNames: ["Figma"], cask: "figma",
               server: MCPSuggestion(name: "figma-desktop", title: "Figma (desktop)", why: "Reads the frame selected in Figma: layout, styles, components, and variables",
                                     kind: .url, target: "http://127.0.0.1:3845/mcp", signsIn: false),
               setup: "In a Figma design file, open Quick Actions and run Enable desktop MCP server. Keep Figma open while the agent uses it.",
               fits: [.web, .apple, .design]),
        MCPApp(id: "artcraft", name: "ArtCraft apps", category: .design,
               summary: "Open-source creative apps (PhotoCraft, VectorCraft, FilmCraft, PdfCraft, SoundCraft, DeckCraft, CADCraft and more), installed and updated by the ArtCraft Launcher. Each can be driven from a CLI, a JSON control channel, or MCP.",
               homepage: "https://getartcraft.com/apps", appNames: ["ArtCraft Launcher", "ArtCraft"] + craftApps,
               download: "https://github.com/storytold/craft-launcher/releases/latest",
               setup: "Most are in early alpha or development. Install the ones you want from the launcher; each app's page explains its MCP setup.",
               fits: [.design]),
        MCPApp(id: "blender", name: "Blender", category: .threeD,
               summary: "Free 3D modeling, animation, and rendering. With Blender MCP an agent builds and edits scenes, materials, and assets in the open file.",
               homepage: "https://www.blender.org", appNames: ["Blender"], cask: "blender",
               server: MCPSuggestion(name: "blender", title: "Blender", why: "Builds and edits the scene open in Blender: objects, materials, cameras, renders",
                                     kind: .command, target: "uvx mcp-for-blender", signsIn: false),
               setup: "Install the add-on once (Set Up MCP), then enable \"Blender MCP\" in Blender's Preferences › Add-ons. It starts with Blender.",
               setupCommand: ["uvx", "mcp-for-blender", "install-addon"], fits: [.games, .design]),
        MCPApp(id: "godot", name: "Godot", category: .games,
               summary: "Free, open-source game engine for 2D and 3D. Its MCP server lets an agent launch the editor, run the project, and read debug output.",
               homepage: "https://godotengine.org", appNames: ["Godot", "Godot_mono"], cask: "godot",
               server: MCPSuggestion(name: "godot", title: "Godot", why: "Launches the Godot editor, runs the project, and reads its debug output",
                                     kind: .command, target: "npx -y @coding-solo/godot-mcp", signsIn: false),
               fits: [.godot, .games]),
        MCPApp(id: "unity-hub", name: "Unity Hub", category: .games,
               summary: "Installs and manages Unity editors and projects. Unity's AI tools and community MCP servers attach to the editor.",
               homepage: "https://unity.com/download", appNames: ["Unity Hub"], cask: "unity-hub", fits: [.games]),
        MCPApp(id: "roblox-studio", name: "Roblox Studio", category: .games,
               summary: "Builds Roblox experiences. It ships its own MCP server, so an agent can read and edit the open place.",
               homepage: "https://create.roblox.com", appNames: ["RobloxStudio"], cask: "robloxstudio",
               server: MCPSuggestions.roblox, fits: [.roblox]),
        MCPApp(id: "docker", name: "Docker Desktop", category: .dev,
               summary: "Runs databases and services in containers. Its MCP Toolkit offers a catalog of ready MCP servers behind one gateway.",
               homepage: "https://www.docker.com/products/docker-desktop/", appNames: ["Docker"], cask: "docker-desktop",
               server: MCPSuggestion(name: "MCP_DOCKER", title: "Docker MCP Toolkit", why: "One gateway to the MCP servers enabled in Docker Desktop's MCP Toolkit",
                                     kind: .command, target: "docker mcp gateway run", signsIn: false),
               setup: "In Docker Desktop, turn on the MCP Toolkit (Settings › Beta features) and enable the servers you want.",
               fits: [.any]),
        MCPApp(id: "vscode", name: "Visual Studio Code", category: .dev,
               summary: "Code editor with agents and MCP built in. A familiar place to read what an agent changed.",
               homepage: "https://code.visualstudio.com", appNames: ["Visual Studio Code"], cask: "visual-studio-code", fits: [.any]),
        MCPApp(id: "xcode", name: "Xcode", category: .dev,
               summary: "Apple's IDE for iPhone, iPad, and Mac apps. XcodeBuildMCP builds, runs, and tests projects and drives the simulator.",
               homepage: "https://developer.apple.com/xcode/", appNames: ["Xcode", "Xcode-beta"],
               download: "https://apps.apple.com/app/xcode/id497799835", server: MCPSuggestions.xcode, fits: [.apple]),
        MCPApp(id: "android-studio", name: "Android Studio", category: .dev,
               summary: "Google's IDE and emulators for Android apps, and the SDK that Flutter and React Native builds need.",
               homepage: "https://developer.android.com/studio", appNames: ["Android Studio"], cask: "android-studio", fits: []),
    ]

    public static func app(_ id: String) -> MCPApp? { catalog.first { $0.id == id } }

    /// Folders that hold apps on this Mac.
    public static func roots(home: String = NSHomeDirectory()) -> [String] {
        ["/Applications", "/Applications/Utilities", home + "/Applications"]
    }

    /// Where the app is, or nil.
    public static func location(_ app: MCPApp, roots: [String] = roots(), fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        for root in roots {
            for name in app.appNames {
                let path = (root as NSString).appendingPathComponent(name + ".app")
                if fileExists(path) { return path }
            }
        }
        return nil
    }

    /// Whether an app fits a product, from what MCP suggestions read in its folders and stack.
    public static func fits(_ app: MCPApp, _ signals: MCPSuggestions.Signals) -> Bool {
        app.fits.contains { fit in
            switch fit {
            case .any: signals.hasCode
            case .web: signals.web
            case .apple: signals.apple
            case .games: signals.game || signals.godot || signals.roblox
            case .godot: signals.godot
            case .roblox: signals.roblox
            case .design: signals.design
            }
        }
    }

    /// The MCP servers of installed apps that fit the product, for its MCP tab.
    public static func servers(installed: Set<String>, signals: MCPSuggestions.Signals) -> [MCPSuggestion] {
        catalog.filter { installed.contains($0.id) && fits($0, signals) }.compactMap(\.server)
    }
}
