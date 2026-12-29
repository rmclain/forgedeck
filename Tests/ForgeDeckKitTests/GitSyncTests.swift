import Foundation
import Testing
@testable import ForgeDeckKit

@Suite("GitSync candidate filtering, prompt, and report parsing")
struct GitSyncTests {
    @Test("candidates skips non-repos, missing folders, demo, archived, detached, conflicted, and clean repos")
    func candidateFiltering() {
        var portfolio = Portfolio()
        var cache = ObservationCache()

        func addProduct(name: String, demo: Bool = false, archived: Bool = false, git: GitSnapshot) -> LocalCheckout {
            var product = Product(name: name, group: "Products")
            product.slug = name.lowercased()
            product.isDemo = demo
            if archived { product.lifecycle = .archived }
            var checkout = LocalCheckout()
            checkout.name = name
            checkout.path = "/tmp/\(name)"
            product.checkouts = [checkout]
            portfolio.products.append(product)
            cache.git[checkout.id] = git
            return checkout
        }

        // 1. Dirty real repo -> INCLUDED
        var dirty = GitSnapshot()
        dirty.available = true; dirty.isRepository = true; dirty.branch = "main"; dirty.unstaged = 3; dirty.upstream = "origin/main"
        let dirtyCheckout = addProduct(name: "DirtyRepo", git: dirty)

        // 2. Ahead real repo -> INCLUDED
        var ahead = GitSnapshot()
        ahead.available = true; ahead.isRepository = true; ahead.branch = "main"; ahead.ahead = 2; ahead.upstream = "origin/main"
        let aheadCheckout = addProduct(name: "AheadRepo", git: ahead)

        // 3. Not a Git repo -> SKIPPED
        var nonRepo = GitSnapshot()
        nonRepo.available = true; nonRepo.isRepository = false
        _ = addProduct(name: "PlainFolder", git: nonRepo)

        // 4. Missing folder -> SKIPPED
        var missing = GitSnapshot()
        missing.available = false; missing.isRepository = false
        _ = addProduct(name: "MissingFolder", git: missing)

        // 5. Detached HEAD -> SKIPPED
        var detached = GitSnapshot()
        detached.available = true; detached.isRepository = true; detached.isDetached = true; detached.unstaged = 1
        _ = addProduct(name: "DetachedRepo", git: detached)

        // 6. Conflicted -> SKIPPED
        var conflicted = GitSnapshot()
        conflicted.available = true; conflicted.isRepository = true; conflicted.branch = "main"; conflicted.conflicted = 1
        _ = addProduct(name: "ConflictedRepo", git: conflicted)

        // 7. Clean & synced -> SKIPPED
        var clean = GitSnapshot()
        clean.available = true; clean.isRepository = true; clean.branch = "main"; clean.upstream = "origin/main"
        _ = addProduct(name: "CleanRepo", git: clean)

        // 8. Demo dirty repo -> SKIPPED
        _ = addProduct(name: "DemoDirty", demo: true, git: dirty)

        // 9. Archived dirty repo -> SKIPPED
        _ = addProduct(name: "ArchivedDirty", archived: true, git: dirty)

        let found = GitSync.candidates(in: portfolio, cache: cache)
        #expect(found.map(\.checkoutID) == [dirtyCheckout.id, aheadCheckout.id])
        #expect(found[0].summary == "3 uncommitted")
        #expect(found[1].summary == "2 ahead")
    }

    @Test("report round-trip checks run UUID and prompt includes safety guardrails")
    func reportAndPrompt() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "forgedeck-gitsync-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir.appending(path: ".forgedeck"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runID = UUID()
        let otherID = UUID()
        let target = GitSyncTarget(
            productID: UUID(), productName: "TierBook", productSlug: "tierbook",
            checkoutID: UUID(), checkoutName: "wp-tierbook", checkoutPath: dir.path,
            branch: "main", dirtyCount: 2, ahead: 1, behind: 0, stashes: 1, hasUpstream: true, ciFailing: false
        )

        let prompt = GitSync.prompt(for: target, run: runID)
        #expect(prompt.contains("git rev-parse --is-inside-work-tree"))
        #expect(prompt.contains("NEVER stage or commit secrets"))
        #expect(prompt.contains("NEVER force-push"))
        #expect(prompt.contains("leave stashes untouched"))
        #expect(prompt.contains(runID.uuidString))
        #expect(!prompt.contains("git lfs pull"))
        var lfs = target
        lfs.usesLargeFiles = true
        #expect(GitSync.prompt(for: lfs, run: runID).contains("after pulling, run `git lfs pull`"))

        let report = GitSync.Report(run: runID, status: .synced, summary: "Committed 2 files and pushed to origin/main", commit: "abc1234", pushed: true, warnings: ["1 stash left untouched"])
        let data = try JSONCoding.encoder(pretty: true).encode(report)
        try data.write(to: dir.appending(path: GitSync.reportRelativePath))

        #expect(GitSync.readReport(checkoutPath: dir.path, run: otherID) == nil)
        let read = try #require(GitSync.readReport(checkoutPath: dir.path, run: runID))
        #expect(read.status == .synced)
        #expect(read.pushed == true)

        GitSync.removeReport(checkoutPath: dir.path)
        #expect(GitSync.readReport(checkoutPath: dir.path, run: runID) == nil)
    }
}
