import Foundation

// MCP servers the MCP tab suggests for a product, from a short catalog of well-known servers matched to what is in
// its folder (package.json, Package.swift, a Roblox project) and its stack. Nothing connects to a server and nothing
// runs to decide this. Every suggestion installs without a token: a program the agent starts, or an address that
// signs in through the browser the first time it is used. Adding one goes through MCPEditor like a typed server.

public struct MCPSuggestion: Sendable, Hashable, Identifiable {
    /// The server's name in the agent's config.
    public var name: String
    public var title: String
    public var why: String
    public var kind: MCPAddKind
    /// The command, or the https address.
    public var target: String
    /// An address that asks the person to sign in through the browser on first use. Only Claude Code is known to do that.
    public var signsIn: Bool

    public var id: String { name }

    /// The package npx runs, without a version, for matching an installed server.
    var package: String? {
        guard kind == .command else { return nil }
        let words = MCPEditor.split(target)
        guard words.first == "npx", let package = words.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return nil }
        return MCPSuggestions.bare(package)
    }

    var host: String? { kind == .url ? URLComponents(string: target)?.host?.lowercased() : nil }
}

public enum MCPSuggestions {
    /// What a product's folders and stack say it is.
    public struct Signals: Sendable, Hashable {
        public var web = false
        public var apple = false
        public var roblox = false
        public var supabase = false
        public var stripe = false
        public var sentry = false
        public var vercel = false
        public var hasCode = false
        /// A game: an engine project or game libraries. Godot projects also set `godot`.
        public var game = false
        public var godot = false
        /// A Unity project. Also sets `game`.
        public var unity = false
        /// An Unreal Engine project (a .uproject file). Also sets `game`.
        public var unreal = false
        /// Visual or media work: 3D, video, animation, design.
        public var design = false

        public init() {}
    }

    static let context7 = MCPSuggestion(name: "context7", title: "Context7", why: "Up-to-date docs and examples for the libraries in the code",
                                        kind: .command, target: "npx -y @upstash/context7-mcp", signsIn: false)
    static let playwright = MCPSuggestion(name: "playwright", title: "Playwright", why: "Drives a real browser to click through the pages and check them",
                                          kind: .command, target: "npx -y @playwright/mcp@latest", signsIn: false)
    static let devtools = MCPSuggestion(name: "chrome-devtools", title: "Chrome DevTools", why: "Reads the console, network requests, and performance of a page in Chrome",
                                        kind: .command, target: "npx -y chrome-devtools-mcp@latest", signsIn: false)
    static let xcode = MCPSuggestion(name: "XcodeBuildMCP", title: "XcodeBuildMCP", why: "Builds, runs, and tests Swift and Xcode projects, and drives the simulator",
                                     kind: .command, target: "npx -y xcodebuildmcp@latest", signsIn: false)
    public static let robloxStudioPath = "/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP"
    static let roblox = MCPSuggestion(name: "Roblox_Studio", title: "Roblox Studio", why: "Reads and edits the open place in Roblox Studio",
                                      kind: .command, target: robloxStudioPath, signsIn: false)
    static let supabase = MCPSuggestion(name: "supabase", title: "Supabase", why: "Reads the database schema, runs queries, and checks logs of the Supabase project",
                                        kind: .url, target: "https://mcp.supabase.com/mcp", signsIn: true)
    static let stripe = MCPSuggestion(name: "stripe", title: "Stripe", why: "Looks up customers, products, and payments, and searches Stripe's docs",
                                      kind: .url, target: "https://mcp.stripe.com", signsIn: true)
    static let sentry = MCPSuggestion(name: "sentry", title: "Sentry", why: "Reads the errors and traces Sentry caught",
                                      kind: .url, target: "https://mcp.sentry.dev/mcp", signsIn: true)
    static let vercel = MCPSuggestion(name: "vercel", title: "Vercel", why: "Reads deployments, build logs, and projects on Vercel",
                                      kind: .url, target: "https://mcp.vercel.com", signsIn: true)

    /// The catalog's servers that fit, best first. `robloxStudioInstalled` keeps the Studio server to Macs that have it.
    /// `apps` are the servers of installed apps that fit (MCPApps.servers); each is listed once.
    public static func suggestions(_ signals: Signals, robloxStudioInstalled: Bool, apps: [MCPSuggestion] = []) -> [MCPSuggestion] {
        var out: [MCPSuggestion] = []

        if signals.apple { out.append(xcode) }
        if signals.roblox, robloxStudioInstalled { out.append(roblox) }
        if signals.web { out += [playwright, devtools] }
        if signals.supabase { out.append(supabase) }
        if signals.stripe { out.append(stripe) }
        if signals.sentry { out.append(sentry) }
        if signals.vercel { out.append(vercel) }
        if signals.hasCode { out.append(context7) }
        var seen = Set(out.map(\.name))
        for app in apps where seen.insert(app.name).inserted { out.append(app) }
        return out
    }

    /// The suggestions an agent can add that are not already loaded. Matched by name, npx package, or address host.
    public static func available(_ suggestions: [MCPSuggestion], program: String, loaded: [MCPServerEntry]) -> [MCPSuggestion] {
        guard MCPEditor.supports(program), !MCPEditor.scopes(program).isEmpty else { return [] }
        let names = Set(loaded.map { $0.name.lowercased() })
        let packages = Set(loaded.compactMap { $0.package.map(bare) })
        let hosts = Set(loaded.compactMap { $0.host?.split(separator: ":").first.map { String($0).lowercased() } })
        return suggestions.filter { suggestion in
            if suggestion.signsIn && program != "claude" { return false }
            if names.contains(suggestion.name.lowercased()) { return false }
            if let package = suggestion.package, packages.contains(package) { return false }
            if let host = suggestion.host, hosts.contains(host) { return false }
            return true
        }
    }

    /// A package name without its version: @playwright/mcp@latest → @playwright/mcp, xcodebuildmcp@1.2 → xcodebuildmcp.
    static func bare(_ package: String) -> String {
        let scoped = package.hasPrefix("@")
        let body = scoped ? String(package.dropFirst()) : package
        let name = body.split(separator: "@", maxSplits: 1).first.map(String.init) ?? body
        return (scoped ? "@" : "") + name.lowercased()
    }

    // MARK: Reading the product

    /// Reads a few known files in each folder and the product's stack. Missing files are fine.
    public static func signals(folders: [String], stack: [String]) -> Signals {
        let fm = FileManager.default
        var signals = Signals()
        let words = Set(stack.map { $0.lowercased() })
        if !words.isDisjoint(with: ["swift", "swiftui", "ios", "macos", "xcode", "visionos", "watchos"]) { signals.apple = true }
        if !words.isDisjoint(with: ["roblox", "luau"]) { signals.roblox = true }
        if !words.isDisjoint(with: ["web", "react", "next.js", "nextjs", "vue", "svelte", "astro", "vite", "wordpress", "php", "html"]) { signals.web = true }
        if words.contains("supabase") { signals.supabase = true }
        if words.contains("stripe") { signals.stripe = true }
        if words.contains("vercel") { signals.vercel = true }
        if !words.isDisjoint(with: ["game", "games", "unity", "godot", "phaser", "three.js", "threejs", "bevy", "love2d", "pixi", "babylon", "unreal"]) { signals.game = true }
        if words.contains("godot") { signals.godot = true }
        if words.contains("unity") { signals.unity = true }
        if !words.isDisjoint(with: ["unreal", "unreal engine", "ue5"]) { signals.unreal = true; signals.game = true }
        if !words.isDisjoint(with: ["design", "3d", "blender", "video", "animation", "media", "figma", "motion"]) { signals.design = true }
        for folder in folders {
            let root = URL(fileURLWithPath: folder)
            func exists(_ name: String) -> Bool { fm.fileExists(atPath: root.appending(path: name).path) }
            guard fm.fileExists(atPath: folder) else { continue }
            signals.hasCode = true
            if exists("Package.swift") || ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
                signals.apple = true
            }
            if exists("default.project.json") || exists("aftman.toml") || exists("rokit.toml") || exists("wally.toml") { signals.roblox = true }
            if exists("vercel.json") || exists(".vercel") { signals.vercel = true }
            if exists("project.godot") { signals.godot = true; signals.game = true }
            if exists("ProjectSettings/ProjectVersion.txt") { signals.unity = true; signals.game = true }
            if ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).contains(where: { $0.hasSuffix(".uproject") }) { signals.unreal = true; signals.game = true }
            if exists("supabase/config.toml") { signals.supabase = true }
            if exists("wp-content") || exists("style.css") && exists("functions.php") { signals.web = true }
            if let data = fm.contents(atPath: root.appending(path: "package.json").path), data.count < 1_000_000,
               let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                var deps = Set<String>()
                for key in ["dependencies", "devDependencies"] { deps.formUnion(((json[key] as? [String: Any]) ?? [:]).keys) }
                let webPackages: Set<String> = ["react", "react-dom", "next", "vue", "nuxt", "svelte", "@sveltejs/kit", "astro", "vite", "@angular/core", "solid-js", "remix", "@remix-run/react"]
                if !deps.isDisjoint(with: webPackages) { signals.web = true }
                if deps.contains(where: { $0.hasPrefix("@supabase/") }) { signals.supabase = true }
                if deps.contains("stripe") || deps.contains("@stripe/stripe-js") { signals.stripe = true }
                if deps.contains(where: { $0.hasPrefix("@sentry/") }) { signals.sentry = true }
                if !deps.isDisjoint(with: ["phaser", "three", "pixi.js", "@babylonjs/core", "kaplay", "kaboom", "excalibur"]) { signals.game = true }
                if !deps.isDisjoint(with: ["remotion", "@remotion/cli", "three", "@react-three/fiber"]) { signals.design = true }
            }
        }
        return signals
    }
}
