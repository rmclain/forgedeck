import Foundation

// Group context: one agent session scoped to the products of a sidebar group.
// The session runs in a folder ForgeDeck owns (context/groups/<group>), not in any repository, and every checked
// product's checkouts are added to the agent's allowed folders. GROUP.md is a map, not a dump: the scope rules, how
// to ask the products' graphify graphs before reading files, and a short brief plus the Memory of each product.
// Graphs are rebuilt with graphify's code-only update (no model, no AI cost) when missing or built from an older
// commit, and merged into one graph for the group so a question across products is one query.
// Nothing here is sent anywhere, and no repository gets a file except graphify's own graphify-out/.

/// How a checkout's graphify graph compares with its checkout.
public enum GraphFreshness: String, Sendable, Equatable {
    /// Built from the commit the checkout is on.
    case current
    /// Built from another commit, or by a graphify that did not record one.
    case stale
    /// No graph yet.
    case missing

    public var title: String {
        switch self {
        case .current: "Graph current"
        case .stale: "Graph out of date"
        case .missing: "No graph"
        }
    }

    public var tone: Tone {
        switch self {
        case .current: .ok
        case .stale: .warn
        case .missing: .muted
        }
    }

    public var needsUpdate: Bool { self != .current }
}

public enum GroupGraphs {
    /// graphify's graph for a checkout.
    public static func graphFile(_ checkout: String) -> URL {
        URL(fileURLWithPath: checkout).appending(path: "graphify-out/graph.json")
    }

    /// The commit graphify built the graph from. It writes `built_at_commit` as the last key, so only the end of the
    /// file is read: a graph can be tens of megabytes.
    public static func builtAtCommit(_ checkout: String) -> String? {
        let url = graphFile(checkout)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let tail: UInt64 = 4_096
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        return commit(in: String(decoding: data, as: UTF8.self))
    }

    /// `"built_at_commit": "<sha>"` in a piece of graph.json.
    static func commit(in text: String) -> String? {
        guard let range = text.range(of: #""built_at_commit"\s*:\s*"([0-9a-fA-F]{7,64})""#, options: .regularExpression) else { return nil }
        let match = String(text[range])
        guard let quote = match.dropLast().lastIndex(of: "\"") else { return nil }
        return String(match[match.index(after: quote)..<match.index(before: match.endIndex)]).lowercased()
    }

    /// Whether a checkout's graph matches the commit it is on. With no known commit, a graph that exists counts as current.
    public static func freshness(_ checkout: String, head: String?, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                 builtAt: (String) -> String? = builtAtCommit) -> GraphFreshness {
        guard fileExists(graphFile(checkout).path) else { return .missing }
        guard let head = head?.lowercased(), !head.isEmpty else { return .current }
        guard let built = builtAt(checkout) else { return .stale }
        return head.hasPrefix(built) || built.hasPrefix(head) ? .current : .stale
    }

    /// Whether the checkout's top-level .gitignore keeps graphify-out/ out of Git. A nested or global ignore isn't read.
    public static func isIgnored(_ checkout: String) -> Bool {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: checkout).appending(path: ".gitignore"), encoding: .utf8) else { return false }
        return ignores(text)
    }

    static func ignores(_ gitignore: String) -> Bool {
        gitignore.split(whereSeparator: \.isNewline).contains { line in
            let rule = line.trimmingCharacters(in: .whitespaces)
            return ["graphify-out", "graphify-out/", "/graphify-out", "/graphify-out/", "graphify-out/*", "/graphify-out/*"].contains(rule)
        }
    }

    /// graphify's code-only update: builds the graph when there is none, else re-extracts what changed. No model runs.
    public static func updateRequest(graphify: URL, checkout: String) -> ProcessRequest {
        ProcessRequest(executable: graphify, arguments: ["update", checkout], workingDirectory: URL(fileURLWithPath: checkout, isDirectory: true),
                       environment: quietEnvironment(graphify), timeout: 900, maxOutputBytes: 200_000)
    }

    /// One graph for the group, from each product's graph. Deterministic: no model runs.
    public static func mergeRequest(graphify: URL, graphs: [String], output: URL) -> ProcessRequest {
        ProcessRequest(executable: graphify, arguments: ["merge-graphs"] + graphs + ["--out", output.path],
                       workingDirectory: output.deletingLastPathComponent(), environment: quietEnvironment(graphify), timeout: 300, maxOutputBytes: 200_000)
    }

    /// No colors, no tips, and a PATH that finds graphify's own tools when the app started from Finder.
    static func quietEnvironment(_ program: URL) -> [String: String] {
        var environment = Toolbox.quietEnvironment(for: program)
        environment["GRAPHIFY_NO_TIPS"] = "1"
        return environment
    }
}

/// One product in a group session, as the sheet and GROUP.md see it.
public struct GroupMember: Sendable, Equatable, Identifiable {
    public var id: UUID { product.id }
    public var product: Product
    /// The checkout the graph is built in: the product's primary checkout, when it is on this Mac.
    public var checkout: LocalCheckout?
    public var graph: GraphFreshness

    public init(product: Product, checkout: LocalCheckout?, graph: GraphFreshness) {
        self.product = product
        self.checkout = checkout
        self.graph = graph
    }

    /// Why the product can't join, or nil when it can.
    public var unavailable: String? {
        if product.isDemo { return "Demo product: no code on this Mac" }
        if checkout == nil { return "No checkout on this Mac" }
        return nil
    }
}

public enum GroupContext {
    /// The group's products that are not archived, in sidebar order, each with its graph state.
    public static func members(of group: String, portfolio: Portfolio, cache: ObservationCache,
                               fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                               builtAt: (String) -> String? = GroupGraphs.builtAtCommit) -> [GroupMember] {
        portfolio.products.filter { $0.group == group && !$0.isArchived }.map { product in
            let checkout = product.isDemo ? nil : product.primaryCheckout.flatMap { fileExists($0.path) ? $0 : nil }
            let graph = checkout.map { GroupGraphs.freshness($0.path, head: cache.git[$0.id]?.headSHA, fileExists: fileExists, builtAt: builtAt) } ?? .missing
            return GroupMember(product: product, checkout: checkout, graph: graph)
        }
    }

    /// Writes GROUP.md for the chosen members and returns the session: the group folder as its working directory and
    /// every member's checkouts as readable folders. `mergedGraph` is the group's graph when one was built.
    public static func write(group: String, members: [GroupMember], cache: ObservationCache, location: ContextLocation,
                             mergedGraph: URL? = nil, now: Date = .now) throws -> AgentContextBundle {
        let chosen = members.filter { $0.unavailable == nil }
        let folder = location.groupFolder(group)
        try location.prepare(folder)
        let names = chosen.map(\.product.name)
        let withGraph = chosen.filter { $0.checkout.map { GroupGraphs.graphFile($0.path) }.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        let withoutGraph = chosen.filter { member in !withGraph.contains { $0.id == member.id } }

        var lookup = ["## Look things up in the graphs first", "",
                      "A graphify query answers \"what touches X\" in a few hundred tokens; reading files costs thousands. Before you open files:"]
        if let merged = mergedGraph, FileManager.default.fileExists(atPath: merged.path) {
            lookup.append("- Across the group: `graphify query \"<question>\" --graph \(RepoBrief.home(merged.path))` (merged from the products' graphs).")
        }
        if !withGraph.isEmpty { lookup.append("- In one product: the `graphify query` command under its name below.") }
        if !withoutGraph.isEmpty { lookup.append("- No graph for \(withoutGraph.map(\.product.name).joined(separator: ", ")): read its files directly.") }
        lookup.append("Open files for the detail a query can't give, and read the real file before you change it.")

        let header = """
        # Group context: \(group)

        Written by \(Brand.name) \(ISO8601DateFormatter().string(from: now)). It holds names, paths, and structure only: no secrets, no customer data.

        ## Scope
        You work across \(chosen.count) product\(chosen.count == 1 ? "" : "s") of the \(group) group: \(names.joined(separator: ", ")). \
        Their checkouts are added to your allowed folders. Your working directory is this context folder, not a repository.
        - Change files only in these checkouts. Leave every other folder alone.
        - Commit in each repository separately, with a message that says what changed for that product.
        - Each product's Memory below applies to work in that product.
        """
        let sections = chosen.map { member -> String in
            var text = RepoBrief.make(member.product, cache: cache, packs: nil, includePack: false, isPrimary: false)
            let memory = ProductMemory.contextSection(member.product)
            text += "\n\n" + (memory.hasPrefix("## ") ? "#" + memory : memory)
            return text
        }
        let text = Redactor().redact(([header, lookup.joined(separator: "\n")] + sections).joined(separator: "\n\n---\n\n")) + "\n"
        let file = location.groupContextFile(group)
        try Data(text.utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        var seen = Set([folder.path])
        let readable = chosen.flatMap { $0.product.checkouts.map(\.path) }.filter { FileManager.default.fileExists(atPath: $0) && seen.insert($0).inserted }
        return AgentContextBundle(contextFile: file, workingDirectory: folder.path, readableFolders: readable, relatedNames: names,
                                  approxTokens: text.utf8.count / 4, contextFolders: [folder.path])
    }
}
