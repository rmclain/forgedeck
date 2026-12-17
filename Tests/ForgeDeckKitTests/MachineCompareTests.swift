import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct MachineCompareTests {
    @Test func theSameRepositoryHasOneIdentityWhateverTheURLForm() {
        let https = RepositoryIdentity.make("https://github.com/Me/Island.git")
        #expect(https != nil && https == RepositoryIdentity.make("git@github.com:me/island.git"))
        #expect(https == RepositoryIdentity.make("ssh://git@github.com/me/island"))
        #expect(https != RepositoryIdentity.make("https://github.com/me/island-2"))
        #expect(https.map { !$0.contains("island") && $0.count == 24 } == true, "a hash, not the name")
        #expect(RepositoryIdentity.make("not a url") == nil)
    }

    @Test func theCounterpartIsTheSameRepositoryThenTheSameName() {
        var portfolio = Portfolio()
        var cache = ObservationCache()
        func product(_ name: String, remotes: [String: String], demo: Bool = false) -> Product {
            var product = Product(name: name)
            product.isDemo = demo
            var checkout = LocalCheckout()
            checkout.name = Slug.make(name)
            checkout.path = "/code/\(checkout.name)"
            product.checkouts = [checkout]
            var git = GitSnapshot()
            git.remotes = remotes
            cache.git[checkout.id] = git
            return product
        }
        let demo = product("Island", remotes: ["origin": "https://github.com/me/island"], demo: true)
        let fork = product("Island Fork", remotes: ["origin": "https://github.com/you/island", "upstream": "https://github.com/me/island"])
        let notes = product("Notes", remotes: [:])
        portfolio.products = [demo, fork, notes]

        let island = RemoteProduct(slug: "island", name: "Island", openIssues: 0, plans: [])
        var byRepository = island
        byRepository.git = RemoteGit(repository: RepositoryIdentity.make("git@github.com:me/island.git"), branch: "main", sha: "abcdef1")
        let found = MachineCompare.counterpart(for: byRepository, portfolio: portfolio, cache: cache)
        #expect(found?.productID == fork.id && found?.byName == false, "a fork whose upstream is the host's origin matches; a demo never does")

        var byName = RemoteProduct(slug: "notes", name: "Notes", openIssues: 0, plans: [])
        byName.git = RemoteGit(branch: "main", sha: "abcdef1")
        #expect(MachineCompare.counterpart(for: byName, portfolio: portfolio, cache: cache)?.byName == true, "no identity: the slug")
        byName.slug = "other"
        #expect(MachineCompare.counterpart(for: byName, portfolio: portfolio, cache: cache) == nil)
    }

    /// Two clones of one repository: "here" is this Mac's checkout, the host's commits are made in "there".
    @Test func gitSaysWhichMacIsAheadAndFetchesAMissingCommitOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "compare-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let origin = try TestRepo.create(at: root.appending(path: "origin"))
        try git(["clone", "-q", origin.path, root.appending(path: "here").path], in: root)
        let here = TestRepo(url: root.appending(path: "here"))
        let base = try here.head()
        var checkout = LocalCheckout()
        checkout.name = "here"
        checkout.path = here.path
        let counterpart = RemoteCounterpart(productID: UUID(), productName: "Island", checkout: checkout, byName: false)
        let service = GitService()
        func snapshot() async -> GitSnapshot { await service.snapshot(path: here.path) }
        func compare(_ sha: String, ahead: Int? = nil, uncommitted: Int = 0, fetch: Bool = true) async -> MachineComparison {
            await MachineCompare.compare(counterpart, here: await snapshot(), there: RemoteGit(branch: "main", sha: sha, ahead: ahead, uncommitted: uncommitted),
                                         git: service, fetch: fetch)
        }

        #expect(await compare(base).position == .same)
        let mine = try here.commit(file: "a.txt", content: "a\n", message: "mine")
        #expect(await compare(base).position == .hereAhead(1))
        #expect(await compare(base).headline(host: "Studio Mac") == "This Mac is 1 commit ahead")

        // The host pushed two commits this Mac hasn't fetched: one fetch finds them.
        try origin.commit(file: "b.txt", content: "b\n", message: "theirs 1")
        let theirs = try origin.commit(file: "c.txt", content: "c\n", message: "theirs 2")
        let fetched = await compare(theirs)
        #expect(fetched.fetched && fetched.position == .diverged(here: 1, there: 2) && fetched.newest == .both)
        try git(["reset", "-q", "--hard", base], in: here.url)
        #expect(await compare(theirs).position == .thereAhead(2))
        #expect(await compare(theirs).headline(host: "Studio Mac") == "Studio Mac is 2 commits ahead")
        _ = mine

        // A commit only on the host: not found even after fetching, and the host's own count says it was never pushed.
        let unpushed = "0123456789abcdef0123456789abcdef01234567"
        let lost = await compare(unpushed, ahead: 3)
        #expect(lost.position == .notHere(unpushed: 3) && lost.headline(host: "Studio Mac") == "Studio Mac has 3 commits not on GitHub")
        #expect(await compare(unpushed, fetch: false).fetched == false, "the caller decides; the app fetches once per host commit")

        // Uncommitted work is reported apart from who is ahead, and both sides having it is a warning.
        try "draft\n".write(to: here.url.appending(path: "README.md"), atomically: true, encoding: .utf8)
        let dirty = await compare(theirs, uncommitted: 4)
        #expect(dirty.uncommitted(host: "Studio Mac") == "Uncommitted on both: this Mac 1, Studio Mac 4" && dirty.tone == .warn)
    }

    @Test func aNameMatchWithNoSharedHistoryIsNotCalledOlderOrNewer() {
        let there = RemoteGit(branch: "main", sha: "abcdef1")
        #expect(MachineCompare.position(.notEnoughHistory, there: there, byName: true) == .unrelated)
        #expect(MachineCompare.position(.notEnoughHistory, there: there, byName: false) == .notHere(unpushed: nil))
        #expect(MachineCompare.position(.behind(2), there: there, byName: true) == .thereAhead(2))
    }
}
