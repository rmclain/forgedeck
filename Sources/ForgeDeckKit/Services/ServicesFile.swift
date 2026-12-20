import Foundation

// Services: the outside tools a person uses to make audio, video, images, 3D, and the rest, written as plain Markdown
// instead of defined one by one in the interface. Two files:
//   - services.md in the ForgeDeck data folder, edited in Settings › Services. Every product sees it.
//   - .forgedeck/services.md in a product's checkout, for what only that project uses. It travels with the repository.
// Both go into each product's CONTEXT.md under "## Services", so every agent ForgeDeck starts knows what is available
// and when to use it. Keys are named, never written: their values stay in ForgeDeck Secrets (the Keychain).
// HTML comments are left out of the context, so the commented samples in a new file cost the agent nothing.

public enum ServicesFile {
    /// The product file, relative to its checkout.
    public static let relativePath = ".forgedeck/services.md"
    /// What goes into CONTEXT.md from each file, at most. A longer file is cut with a note.
    public static let maxContextCharacters = 20_000

    public static func globalFile(_ location: ContextLocation) -> URL { location.servicesFile }

    public static func productFile(checkoutPath: String) -> URL {
        URL(fileURLWithPath: checkoutPath, isDirectory: true).appending(path: relativePath)
    }

    /// The file's text, or nil when it does not exist or cannot be read.
    public static func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// Saves the text, creating `.forgedeck/` when needed. The global file is private to this Mac's account (0600).
    public static func save(_ text: String, to url: URL, privateFile: Bool) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        if privateFile { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    /// The text an agent sees: HTML comments removed, blank runs collapsed, trimmed. Empty when nothing is left.
    public static func visible(_ text: String) -> String {
        var out = text
        while let start = out.range(of: "<!--") {
            guard let end = out.range(of: "-->", range: start.upperBound..<out.endIndex) else {
                out.removeSubrange(start.lowerBound..<out.endIndex)
                break
            }
            out.removeSubrange(start.lowerBound..<end.upperBound)
        }
        out = out.replacingOccurrences(of: #"\n[ \t]*\n(?:[ \t]*\n)+"#, with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the text holds what looks like a key or password. The editor warns; the context masks it anyway.
    public static func looksLikeItHoldsASecret(_ text: String) -> Bool { Redactor.looksLikeSecret(visible(text)) }

    /// The "## Services" section of CONTEXT.md, or nil when neither file has anything visible.
    public static func contextSection(global: String?, project: String?, product: Product) -> String? {
        let shared = global.map(visible).map(clipped) ?? ""
        let own = project.map(visible).map(clipped) ?? ""
        guard !shared.isEmpty || !own.isEmpty else { return nil }
        let cli = Brand.cliName, slug = product.slug
        var text = """
        ## Services

        Outside services and tools the person uses to make audio, video, images, 3D, and more. When a task needs one of \
        these jobs done, use the service listed for it rather than another, and follow each entry's rules.

        - Keys are named here, never written. Their values are in \(Brand.name) Secrets: run the tool with \
        `\(cli) secret run \(slug) -- <program> [args…]` so the key is in its environment. Never ask the person to paste \
        a key into the chat or write one to a file. A key that is not stored yet: ask the person to add it in \(Brand.name) › Secrets.
        - Ask the person before anything that costs money or uploads their work, unless the entry says it is fine.
        - Add or change services when the person asks: shared ones are in \(Brand.name) › Settings › Services, and \
        this project's are in `\(relativePath)` in its repository.
        """
        if !shared.isEmpty { text += "\n\n### For every project\n\n" + demoted(shared) }
        if !own.isEmpty { text += "\n\n### For \(product.name) only (`\(relativePath)`)\n\n" + demoted(own) }
        return text
    }

    /// Headings inside a file sit under the section's own `###`, so `#`, `##`, and `###` become `####`.
    static func demoted(_ text: String) -> String {
        var inFence = false
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.hasPrefix("```") { inFence.toggle() }
            guard !inFence, line.hasPrefix("#") else { return String(line) }
            let hashes = line.prefix { $0 == "#" }.count
            guard hashes < 4, line.dropFirst(hashes).first == " " else { return String(line) }
            return "####" + line.dropFirst(hashes)
        }.joined(separator: "\n")
    }

    static func clipped(_ text: String) -> String {
        guard text.count > maxContextCharacters else { return text }
        return String(text.prefix(maxContextCharacters)) + "\n\n(The file goes on; read it for the rest.)"
    }

    // MARK: Templates

    /// A new shared services.md: everything is a comment until the person writes their own entries.
    public static let globalTemplate = """
    # Services

    <!--
    The tools your projects use for audio, video, images, 3D,
    and more. Every agent \(Brand.name) starts reads this file, with
    comments like this one left out, so it knows what to use.

    One section per service. Useful lines: what to use it for,
    how to run or reach it, the key's name, the docs, and your
    rules (budgets, what needs a yes first).

    Write the NAME of a key, never its value. Store the value in
    \(Brand.name) › Secrets; a Global secret reaches every project.

    Only one project uses it? Put it in that project's
    .forgedeck/services.md instead (its MCP tab).

    Examples to copy: remove the comment markers around one.
    -->

    <!--
    ## ElevenLabs: voices and sound effects
    - Use for: character voices, narration, short sound effects
    - Key: ELEVENLABS_API_KEY
    - Docs: https://elevenlabs.io/docs
    - Rules: ask before a job over $5; save audio under assets/audio/
    -->

    <!--
    ## MediaForge: images, sprites, and 3D models (on this Mac)
    - Use for: sprites, textures, GLB models, game asset packs for Godot or Unity
    - Run: the `mediaforge` MCP server (MCP tab), or `mediaforge` on the command line
    - Rules: stays inside the budget set per project
    -->

    <!--
    ## Replicate: image and video models
    - Use for: concept art, short video clips, upscaling
    - Key: REPLICATE_API_TOKEN
    - Docs: https://replicate.com/docs
    - Rules: show me the model and its price per run first
    -->

    <!--
    ## Suno: music
    - Use for: background music and stingers
    - How: no API here; write the prompt and I will make it, then put the file in assets/music/
    -->
    """

    /// A new project services file.
    public static func projectTemplate(_ product: Product) -> String {
        """
        # Services for \(product.name)

        <!--
        Services only \(product.name) uses. Shared ones live in
        \(Brand.name) › Settings › Services. This file is in the
        repository: write key NAMES only, never values.

        Example:

        ## Hi3D: 3D models from text or images
        - Use for: props and characters as GLB
        - Run: the hi3d MCP server (MCP tab)
        - Rules: costs credits; get a quote and my yes first
        -->
        """
    }
}
