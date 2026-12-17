import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct GroupContextTests {
    let sha = "3f057e7a1b2c3d4e5f60718293a4b5c6d7e8f901"

    @Test func theGraphsCommitIsReadFromTheEndOfGraphJSON() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "graph-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "graphify-out"), withIntermediateDirectories: true)
        // A large graph: the commit is the last key, far past the first few kilobytes.
        let nodes = (0..<3_000).map { "{\"id\":\"n\($0)\",\"label\":\"Node \($0)\"}" }.joined(separator: ",")
        try Data("{\"directed\":true,\"nodes\":[\(nodes)],\"links\":[],\"built_at_commit\":\"\(sha)\"}".utf8)
            .write(to: GroupGraphs.graphFile(folder.path))
        #expect(GroupGraphs.builtAtCommit(folder.path) == sha)
        #expect(GroupGraphs.commit(in: "\"built_at_commit\": \"ABCDEF1\"}") == "abcdef1")
        #expect(GroupGraphs.commit(in: "{\"nodes\":[]}") == nil, "an older graphify records no commit")
    }

    @Test func aGraphIsCurrentOnlyAtTheCheckoutsCommit() {
        let exists: (String) -> Bool = { _ in true }
        #expect(GroupGraphs.freshness("/p", head: sha, fileExists: { _ in false }) == .missing)
        #expect(GroupGraphs.freshness("/p", head: sha, fileExists: exists, builtAt: { _ in sha }) == .current)
        #expect(GroupGraphs.freshness("/p", head: String(sha.prefix(7)), fileExists: exists, builtAt: { _ in sha }) == .current, "a short id matches")
        #expect(GroupGraphs.freshness("/p", head: sha, fileExists: exists, builtAt: { _ in "0000000aaaa" }) == .stale)
        #expect(GroupGraphs.freshness("/p", head: sha, fileExists: exists, builtAt: { _ in nil }) == .stale, "no recorded commit: rebuild")
        #expect(GroupGraphs.freshness("/p", head: nil, fileExists: exists, builtAt: { _ in nil }) == .current, "no known head: keep the graph")
        #expect(GraphFreshness.stale.needsUpdate && GraphFreshness.missing.needsUpdate && !GraphFreshness.current.needsUpdate)
    }

    @Test func graphifyRunsCodeOnlyWithArgumentArrays() {
        let graphify = URL(fileURLWithPath: "/opt/bin/graphify")
        let update = GroupGraphs.updateRequest(graphify: graphify, checkout: "/Users/me/My App; rm -rf ~")
        #expect(update.executable == graphify && update.arguments == ["update", "/Users/me/My App; rm -rf ~"], "the path is one argument, never a shell string")
        #expect(update.environment?["GRAPHIFY_NO_TIPS"] == "1" && update.timeout >= 600)
        let output = URL(fileURLWithPath: "/data/context/groups/saas/graph.json")
        let merge = GroupGraphs.mergeRequest(graphify: graphify, graphs: ["/a/graphify-out/graph.json", "/b/graphify-out/graph.json"], output: output)
        #expect(merge.arguments == ["merge-graphs", "/a/graphify-out/graph.json", "/b/graphify-out/graph.json", "--out", output.path])
        #expect(!update.arguments.contains { ["label", "--backend", "extract"].contains($0) }, "no model-backed command")
    }

    @Test func graphifyOutputIsKnownToBeIgnored() {
        #expect(GroupGraphs.ignores("node_modules\ngraphify-out/\n"))
        #expect(GroupGraphs.ignores("/graphify-out"))
        #expect(!GroupGraphs.ignores("# graphify-out/\nbuild/"))
        #expect(!GroupGraphs.ignores(""))
    }

    @Test func membersAreTheGroupsLiveProductsWithCodeOnThisMac() throws {
        var portfolio = Portfolio()
        var api = Product(name: "Billing API", group: "SaaS")
        var checkout = LocalCheckout()
        checkout.name = "billing-api"
        checkout.path = "/code/billing-api"
        checkout.isGitRepository = true
        api.checkouts = [checkout]
        var web = Product(name: "Web", group: "SaaS")
        web.checkouts = []
        var demo = Product(name: "Demo", group: "SaaS")
        demo.isDemo = true
        demo.checkouts = [checkout]
        var old = Product(name: "Old", group: "SaaS")
        old.lifecycle = .archived
        let other = Product(name: "Blog", group: "Sites")
        portfolio.products = [api, web, demo, old, other]
        var cache = ObservationCache()
        var git = GitSnapshot()
        git.headSHA = sha
        cache.git[checkout.id] = git

        let members = GroupContext.members(of: "SaaS", portfolio: portfolio, cache: cache,
                                           fileExists: { $0 == "/code/billing-api" || $0 == "/code/billing-api/graphify-out/graph.json" },
                                           builtAt: { _ in "0123abc" })
        #expect(members.map(\.product.name) == ["Billing API", "Web", "Demo"], "archived and other groups are left out")
        #expect(members[0].unavailable == nil && members[0].graph == .stale)
        #expect(members[1].unavailable == "No checkout on this Mac")
        #expect(members[2].unavailable?.hasPrefix("Demo product") == true)
    }

    @Test func groupMDScopesTheSessionAndPointsAtTheGraphs() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "group-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let location = ContextLocation(root: root.appending(path: "context"))
        func product(_ name: String, graph: Bool) throws -> GroupMember {
            let path = root.appending(path: "code/\(Slug.make(name))")
            try FileManager.default.createDirectory(at: path.appending(path: "graphify-out"), withIntermediateDirectories: true)
            if graph { try Data("{\"built_at_commit\":\"\(sha)\"}".utf8).write(to: GroupGraphs.graphFile(path.path)) }
            var product = Product(name: name, group: "SaaS")
            var checkout = LocalCheckout()
            checkout.name = Slug.make(name)
            checkout.path = path.path
            product.checkouts = [checkout]
            product.memory = [MemoryNote(text: "Run the tests with make test", kind: .rule)]
            return GroupMember(product: product, checkout: checkout, graph: graph ? .current : .missing)
        }
        let api = try product("Billing API", graph: true), web = try product("Web App", graph: false)
        var demo = api.product
        demo.isDemo = true
        let merged = location.groupGraph("SaaS")
        try FileManager.default.createDirectory(at: merged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: merged)

        let bundle = try GroupContext.write(group: "SaaS", members: [api, web, GroupMember(product: demo, checkout: nil, graph: .missing)],
                                            cache: ObservationCache(), location: location, mergedGraph: merged)
        let text = try String(contentsOf: bundle.contextFile, encoding: .utf8)
        #expect(bundle.contextFile == location.groupContextFile("SaaS") && bundle.contextFile.lastPathComponent == "GROUP.md")
        #expect(bundle.workingDirectory == location.groupFolder("SaaS").path, "the session starts in ForgeDeck's folder, not a repository")
        #expect(Set(bundle.readableFolders) == Set([api.checkout!.path, web.checkout!.path]))
        #expect(bundle.relatedNames == ["Billing API", "Web App"], "the demo product is not in scope")
        #expect(text.contains("You work across 2 products of the SaaS group: Billing API, Web App"))
        #expect(text.contains("Change files only in these checkouts") && text.contains("Commit in each repository separately"))
        #expect(text.contains("Across the group: `graphify query") && text.contains(merged.lastPathComponent))
        #expect(text.contains("No graph for Web App: read its files directly"))
        #expect(text.contains("### Memory") && text.contains("Run the tests with make test"), "each product's rules, under its brief")
        let mode = try FileManager.default.attributesOfItem(atPath: bundle.contextFile.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: api.checkout!.path).appending(path: "GROUP.md").path), "no repository gets a file")
    }
}
