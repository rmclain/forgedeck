import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct SiteForgeTests {
    static let listing = """
    [{"site_id":"shop","name":"Shop","url":"https://shop.localhost","status":"running","stack":"node","code_folder":"/Users/me/Projects/shop","linked":"/Users/me/Projects/shop","repo":"acme/shop"},
     {"site_id":"blog","name":"Blog","url":"https://blog.localhost","status":"stopped","stack":"wordpress","code_folder":"/Users/me/SiteForge/blog/repo","linked":"","repo":"acme/blog"}]
    """

    func product(checkout path: String?, repo: String? = nil) -> Product {
        var product = Product(name: "Shop")
        if let repo {
            var repository = Repository()
            let parts = repo.split(separator: "/").map(String.init)
            repository.owner = parts[0]
            repository.name = parts[1]
            product.repositories = [repository]
        }
        if let path {
            var checkout = LocalCheckout()
            checkout.name = "shop"
            checkout.path = path
            product.checkouts = [checkout]
        }
        return product
    }

    @Test func readsTheSitesListAndNothingElse() throws {
        let sites = try #require(SiteForge.decodeSites(Self.listing))
        #expect(sites.map(\.id) == ["shop", "blog"])
        #expect(sites[0].isRunning && sites[0].runsInPlace && sites[0].codeFolder == "/Users/me/Projects/shop")
        #expect(!sites[1].isRunning && !sites[1].runsInPlace)
        // An older SiteForge without `sites` prints its whole state, passwords included: no list comes of it
        let state = #"{"sites":[{"id":"shop","db_password":"hunter2","admin_password":"pw"}],"docker_running":true}"#
        #expect(SiteForge.decodeSites(state) == nil)
        #expect(SiteForge.decodeSites("") == nil)
        #expect(SiteForge.decodeSites("Usage: siteforge …") == nil)
        // Extra fields are not kept: the model has no place for them
        let extra = #"[{"site_id":"a","name":"A","url":"http://a.localhost","status":"stopped","stack":"static","code_folder":"/a","linked":"","repo":"","db_password":"hunter2"}]"#
        let decoded = try #require(SiteForge.decodeSites(extra))
        let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        #expect(!encoded.contains("hunter2"))
    }

    @Test func matchesAProductByFolderThenByRepository() throws {
        let sites = try #require(SiteForge.decodeSites(Self.listing))
        #expect(SiteForge.site(for: product(checkout: "/Users/me/Projects/shop"), in: sites)?.id == "shop")
        #expect(SiteForge.site(for: product(checkout: "/Users/me/Projects/shop/"), in: sites)?.id == "shop")
        #expect(SiteForge.site(for: product(checkout: "/Users/me/Projects/other", repo: "Acme/Blog"), in: sites)?.id == "blog")
        #expect(SiteForge.site(for: product(checkout: "/Users/me/Projects/other"), in: sites) == nil)
        #expect(SiteForge.site(for: product(checkout: nil, repo: "acme/none"), in: sites) == nil)
    }

    @Test func aFolderReachedThroughALinkMatches() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sf-link-\(UUID().uuidString)")
        let real = root.appending(path: "real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let site = SiteForgeSite(id: "x", name: "X", url: "https://x.localhost", status: "stopped", stack: "node", codeFolder: real.path, linked: real.path)
        #expect(SiteForge.site(for: product(checkout: link.path), in: [site])?.id == "x")
    }

    @Test func answersKeepOnlyTheirMessage() {
        let made = SiteForge.decodeAnswer(#"{"ok":true,"site":{"site_id":"shop","name":"Shop","url":"https://shop.localhost","status":"stopped","stack":"node","code_folder":"/p","linked":"/p","repo":""},"message":"Made Shop"}"#, exitCode: 0)
        #expect(made.ok && made.message == "Made Shop" && made.site?.id == "shop")
        let refused = SiteForge.decodeAnswer(#"{"ok":false,"message":"Shop already runs /p"}"#, exitCode: 1)
        #expect(!refused.ok && refused.message == "Shop already runs /p")
        #expect(SiteForge.decodeAnswer(#"{"ok":false,"error":"unknown site_id"}"#, exitCode: 1).message == "SiteForge has no such site")
        // Log lines before the answer are skipped; output that is no answer is never shown
        #expect(SiteForge.decodeAnswer("pulling images\n{\"ok\":true,\"message\":\"Started\"}", exitCode: 0).message == "Started")
        let unreadable = SiteForge.decodeAnswer(#"{"sites":[{"db_password":"hunter2"}]}"#, exitCode: 0)
        #expect(!unreadable.ok && !unreadable.message.contains("hunter2"))
    }

    @Test func linkingRunsTheCommandLineWithAnArgumentArray() async throws {
        let runner = FakeRunner { request in
            if request.arguments == ["sites"] { return ProcessResult(exitCode: 0, stdout: Self.listing) }
            return ProcessResult(exitCode: 0, stdout: #"{"ok":true,"message":"Made My Shop"}"#)
        }
        let client = SiteForgeClient(executable: URL(fileURLWithPath: "/Applications/SiteForge.app/Contents/MacOS/SiteForge"), runner: runner)
        let answer = try await client.link(folder: "/Users/me/My Shop", name: " My Shop ")
        #expect(answer.ok)
        #expect(runner.requests.last?.arguments == ["link-folder", "/Users/me/My Shop", "name=My Shop"])
        #expect(SiteForge.linkArguments(folder: "/p", name: "") == ["link-folder", "/p"])
        _ = try await client.start("shop")
        #expect(runner.requests.last?.arguments == ["start", "shop"])
        #expect(try await client.sites()?.count == 2)
    }

    @Test func findsTheAppBinaryWhenTheCommandIsNotOnThePath() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sf-app-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "SiteForge.app")
        let binary = app.appending(path: "Contents/MacOS/SiteForge")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let empty = ["PATH": root.path]
        #expect(SiteForge.executable(appURL: app, environment: empty, home: root.path) == binary)
        #expect(SiteForge.executable(appURL: nil, environment: empty, home: root.path)?.path != binary.path)
    }
}
