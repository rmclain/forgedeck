import Foundation

// Agent-driven Git repository sync: iterates through local Git checkouts that have uncommitted work,
// unpushed commits, or upstream commits to pull. Non-Git folders, missing folders, demo/archived products,
// detached HEADs, and already-conflicted repos are always skipped.

public struct GitSyncTarget: Identifiable, Hashable, Sendable {
    public var id: UUID { checkoutID }
    public var productID: UUID
    public var productName: String
    public var productSlug: String
    public var checkoutID: UUID
    public var checkoutName: String
    public var checkoutPath: String
    public var branch: String
    public var dirtyCount: Int
    public var ahead: Int
    public var behind: Int
    public var stashes: Int
    public var hasUpstream: Bool
    public var ciFailing: Bool
    /// The checkout keeps files in Git LFS.
    public var usesLargeFiles = false

    public init(productID: UUID, productName: String, productSlug: String, checkoutID: UUID, checkoutName: String,
                checkoutPath: String, branch: String, dirtyCount: Int, ahead: Int, behind: Int, stashes: Int,
                hasUpstream: Bool, ciFailing: Bool) {
        self.productID = productID
        self.productName = productName
        self.productSlug = productSlug
        self.checkoutID = checkoutID
        self.checkoutName = checkoutName
        self.checkoutPath = checkoutPath
        self.branch = branch
        self.dirtyCount = dirtyCount
        self.ahead = ahead
        self.behind = behind
        self.stashes = stashes
        self.hasUpstream = hasUpstream
        self.ciFailing = ciFailing
    }

    public var needsSync: Bool { dirtyCount > 0 || ahead > 0 || behind > 0 }

    public var summary: String {
        var parts: [String] = []
        if dirtyCount > 0 { parts.append("\(dirtyCount) uncommitted") }
        if ahead > 0 { parts.append("\(ahead) ahead") }
        if behind > 0 { parts.append("\(behind) behind") }
        if stashes > 0 { parts.append("\(stashes) stashed") }
        return parts.isEmpty ? "Clean" : parts.joined(separator: " · ")
    }
}

public enum GitSync {
    public static let reportRelativePath = ".forgedeck/sync-report.json"

    public enum Status: String, Codable, Hashable, Sendable {
        case synced, skipped, conflict, blocked
    }

    public struct Report: Codable, Hashable, Sendable {
        public var run: UUID
        public var status: Status
        public var summary: String
        public var commit: String?
        public var pushed: Bool?
        public var warnings: [String]?

        public init(run: UUID, status: Status, summary: String, commit: String? = nil, pushed: Bool? = nil, warnings: [String]? = nil) {
            self.run = run
            self.status = status
            self.summary = summary
            self.commit = commit
            self.pushed = pushed
            self.warnings = warnings
        }
    }

    /// Returns a sync target if `checkout` is a real, non-detached, non-conflicted Git repository.
    /// Returns nil for demo/archived products, missing folders, or non-Git folders.
    public static func target(for product: Product, checkout: LocalCheckout, cache: ObservationCache) -> GitSyncTarget? {
        guard !product.isDemo, !product.isArchived, !checkout.path.isEmpty else { return nil }
        guard let git = cache.git[checkout.id], git.available, git.isRepository else { return nil }
        guard !git.isDetached, git.conflicted == 0 else { return nil }
        let branch = (git.branch ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else { return nil }
        let remote = checkout.repositoryID.flatMap { cache.remotes[$0] }
        let ciFailing = remote?.defaultBranchRun?.failed == true
        var target = GitSyncTarget(
            productID: product.id,
            productName: product.name,
            productSlug: product.slug,
            checkoutID: checkout.id,
            checkoutName: checkout.name,
            checkoutPath: checkout.path,
            branch: branch,
            dirtyCount: git.changeCount,
            ahead: git.ahead ?? 0,
            behind: git.behind ?? 0,
            stashes: git.stashes,
            hasUpstream: git.upstream != nil,
            ciFailing: ciFailing
        )
        target.usesLargeFiles = git.largeFiles != nil
        return target
    }

    /// All real Git checkouts across active products that currently need syncing (dirty, ahead, or behind).
    /// Non-Git folders, missing folders, detached HEADs, and conflicted checkouts are skipped.
    public static func candidates(in portfolio: Portfolio, cache: ObservationCache) -> [GitSyncTarget] {
        var out: [GitSyncTarget] = []
        for product in portfolio.products where !product.isDemo && !product.isArchived {
            for checkout in product.checkouts {
                if let target = target(for: product, checkout: checkout, cache: cache), target.needsSync {
                    out.append(target)
                }
            }
        }
        return out
    }

    /// Reads `.forgedeck/sync-report.json` if it exists and matches `run`.
    public static func readReport(checkoutPath: String, run: UUID) -> Report? {
        let url = URL(fileURLWithPath: checkoutPath).appending(path: reportRelativePath)
        guard let data = try? Data(contentsOf: url), data.count <= 64 * 1024,
              let report = try? JSONCoding.decoder().decode(Report.self, from: data),
              report.run == run else { return nil }
        return report
    }

    /// Removes `.forgedeck/sync-report.json` after reading so it is never committed into the repository.
    public static func removeReport(checkoutPath: String) {
        let url = URL(fileURLWithPath: checkoutPath).appending(path: reportRelativePath)
        try? FileManager.default.removeItem(at: url)
    }

    /// The prompt sent to the coding agent for one repository sync.
    public static func prompt(for target: GitSyncTarget, run: UUID) -> String {
        let upstreamNote = target.hasUpstream
            ? "Run `git fetch` and `git pull --rebase` to bring in any recent remote changes, then `git push`."
            : "This branch has no upstream configured yet. Commit legitimate local changes; only push if an `origin` remote is configured (`git push -u origin \(target.branch)`), otherwise report status `synced` with `pushed: false`."
        let stashNote = target.stashes > 0
            ? "There \(target.stashes == 1 ? "is 1 stash" : "are \(target.stashes) stashes") in this repo: leave stashes untouched and mention them in `warnings`."
            : "Leave any stashes untouched."
        return """
        Sync the Git repository for **\(target.productName)** (`\(target.checkoutName)`) on branch `\(target.branch)` in `\(target.checkoutPath)`.
        Current state seen by ForgeDeck: \(target.summary).

        Follow these steps strictly, then write the report file and exit:

        1. Verify this folder is a Git repository (`git rev-parse --is-inside-work-tree`). If it is NOT a Git repository, or HEAD is detached, do nothing and write status `"skipped"`.
        2. Run `git status` and inspect `git diff` / untracked files.
           - **NEVER stage or commit secrets, credentials, `.env*` files, private keys, API tokens, `.DS_Store`, `node_modules`, build artifacts, or `.forgedeck/sync-report.json`.** If any sensitive or junk files are present, leave them untracked/unstaged and list them in `warnings`.
           - Stage and commit legitimate uncommitted code/doc changes with a clear, concise commit message summarizing what changed.
        3. \(upstreamNote)
           - If `git pull --rebase` hits a merge conflict, run `git rebase --abort` so the working tree stays clean, do NOT push, and write status `"conflict"` explaining which files conflicted.
           - **NEVER force-push** (`--force` or `--force-with-lease`) on `main` or `master`.\(target.usesLargeFiles ? "\n   - This repository keeps large files in Git LFS: after pulling, run `git lfs pull` so they are downloaded and not left as pointer files. If `git lfs` is missing or the download fails, say so in `warnings`." : "")
        4. \(stashNote)
        5. Write `\(reportRelativePath)` (create `.forgedeck/` if needed, and NEVER git-add `\(reportRelativePath)`) with this exact JSON shape:
           `{"run": "\(run.uuidString)", "status": "synced", "summary": "One concise sentence of what happened", "commit": "short-sha-or-null", "pushed": true, "warnings": []}`
           Valid `status` values: `"synced"`, `"skipped"`, `"conflict"`, `"blocked"`.
        6. Once `\(reportRelativePath)` is written, stop and exit immediately.
        """
    }
}
