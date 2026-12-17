import CryptoKit
import Foundation

// Which Mac has the newest version of a project: this Mac's checkout against the paired Mac's.
// The paired Mac shares its commit, branch, counts, and a one-way hash of its origin URL. This Mac finds the same
// repository by that hash (or, from an older host or a repository with no remote, by the product's slug), then asks
// its own Git how the two commits relate. Git's answer, never commit dates: clocks differ and rebases rewrite dates.
// A commit this Mac doesn't have is fetched once; one still missing after that was never pushed.

/// A repository's identity that two Macs can compare without sharing its URL: a hash of host/owner/name, lowercased,
/// so `git@github.com:o/r.git` and `https://github.com/o/r` match.
public enum RepositoryIdentity {
    public static func make(_ url: String) -> String? {
        guard let parsed = RepositoryURL.parse(url) else { return nil }
        let key = "\(parsed.host)/\(parsed.owner)/\(parsed.name)".lowercased()
        return SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The identity a host shares: its `origin`, or the first remote by name.
    public static func of(_ git: GitSnapshot?) -> String? {
        guard let remotes = git?.remotes, !remotes.isEmpty else { return nil }
        let url = remotes["origin"] ?? remotes.sorted { $0.key < $1.key }[0].value
        return make(url)
    }

    /// Every remote's identity, so a fork with the host's origin as `upstream` still matches.
    public static func all(_ git: GitSnapshot?) -> Set<String> {
        Set((git?.remotes.values).map { $0.compactMap(make) } ?? [])
    }
}

/// This Mac's checkout of a product on the paired Mac.
public struct RemoteCounterpart: Equatable, Sendable {
    public var productID: UUID
    public var productName: String
    public var checkout: LocalCheckout
    /// Matched by the product's slug, not by the repository: an older host, or no remote on either side.
    public var byName: Bool

    public init(productID: UUID, productName: String, checkout: LocalCheckout, byName: Bool) {
        self.productID = productID; self.productName = productName; self.checkout = checkout; self.byName = byName
    }
}

/// How this Mac's checkout and the paired Mac's relate.
public struct MachineComparison: Equatable, Sendable {
    public enum Position: Equatable, Sendable {
        case same
        case hereAhead(Int)
        case thereAhead(Int)
        case diverged(here: Int, there: Int)
        /// The host's commit isn't in this Mac's history, even after a fetch. `unpushed` is the host's own count of
        /// commits ahead of its upstream, when it has one.
        case notHere(unpushed: Int?)
        /// Matched by name, and Git finds no common history: probably not the same project.
        case unrelated
        /// One side's commit is unknown: no commit yet, or the checkout couldn't be read.
        case unknown
    }

    /// Which side has commits the other lacks.
    public enum Newest: String, Sendable { case same, here, there, both, unknown }

    public var position: Position
    public var counterpart: RemoteCounterpart
    public var hereHead: String?
    public var hereBranch: String?
    public var thereBranch: String?
    public var hereUncommitted: Int
    public var thereUncommitted: Int
    /// A fetch ran before this answer.
    public var fetched: Bool
    /// The inputs it was computed from; a new key means compare again.
    public var key: String

    public init(position: Position, counterpart: RemoteCounterpart, hereHead: String?, hereBranch: String?, thereBranch: String?,
                hereUncommitted: Int, thereUncommitted: Int, fetched: Bool, key: String) {
        self.position = position; self.counterpart = counterpart; self.hereHead = hereHead; self.hereBranch = hereBranch
        self.thereBranch = thereBranch; self.hereUncommitted = hereUncommitted; self.thereUncommitted = thereUncommitted
        self.fetched = fetched; self.key = key
    }

    public var newest: Newest {
        switch position {
        case .same: .same
        case .hereAhead: .here
        case .thereAhead, .notHere: .there
        case .diverged: .both
        case .unrelated, .unknown: .unknown
        }
    }

    /// One short phrase, the host named: "Studio Mac is 2 commits ahead".
    public func headline(host: String) -> String {
        switch position {
        case .same: "Same commit on both Macs"
        case .hereAhead(let n): "This Mac is \(Self.commits(n)) ahead"
        case .thereAhead(let n): "\(host) is \(Self.commits(n)) ahead"
        case .diverged(let here, let there): "Both have new commits: this Mac \(here), \(host) \(there)"
        case .notHere(let unpushed):
            if let unpushed, unpushed > 0 { "\(host) has \(Self.commits(unpushed)) not on GitHub" }
            else if fetched { "\(host) is on a commit this Mac can't find" }
            else { "\(host) is on a commit this Mac hasn't fetched" }
        case .unrelated: "No shared history: maybe not the same project"
        case .unknown: "Can't compare yet"
        }
    }

    /// Uncommitted work on each side, or nil when both are clean. Saved in Git or not is separate from who is ahead.
    public func uncommitted(host: String) -> String? {
        switch (hereUncommitted, thereUncommitted) {
        case (0, 0): nil
        case (let here, 0): "\(Self.files(here)) uncommitted on this Mac"
        case (0, let there): "\(Self.files(there)) uncommitted on \(host)"
        case (let here, let there): "Uncommitted on both: this Mac \(here), \(host) \(there)"
        }
    }

    public var tone: Tone {
        if hereUncommitted > 0 && thereUncommitted > 0 { return .warn }
        switch position {
        case .same: return hereUncommitted + thereUncommitted == 0 ? .ok : .accent
        case .hereAhead, .thereAhead: return .accent
        case .diverged, .notHere, .unrelated: return .warn
        case .unknown: return .muted
        }
    }

    /// The branches, when the two Macs are on different ones.
    public func branches(host: String) -> String? {
        guard let here = hereBranch, let there = thereBranch, here != there else { return nil }
        return "This Mac is on \(here), \(host) on \(there)"
    }

    static func commits(_ n: Int) -> String { n == 1 ? "1 commit" : "\(n) commits" }
    static func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }
}

public enum MachineCompare {
    /// This Mac's checkout of the paired Mac's product: the same repository first, then a product with the same slug
    /// whose checkout is a repository. Demo and archived products never match.
    public static func counterpart(for remote: RemoteProduct, portfolio: Portfolio, cache: ObservationCache) -> RemoteCounterpart? {
        let products = portfolio.products.filter { !$0.isDemo && !$0.isArchived }
        func repository(_ checkout: LocalCheckout) -> Bool { cache.git[checkout.id].map { $0.available && $0.isRepository } ?? false }
        if let identity = remote.git?.repository {
            // Primary checkouts first, so a product's worktrees don't win over its main checkout.
            for pass in 0..<2 {
                for product in products {
                    let checkouts = pass == 0 ? Array(product.checkouts.prefix(1)) : Array(product.checkouts.dropFirst())
                    if let checkout = checkouts.first(where: { repository($0) && RepositoryIdentity.all(cache.git[$0.id]).contains(identity) }) {
                        return RemoteCounterpart(productID: product.id, productName: product.name, checkout: checkout, byName: false)
                    }
                }
            }
        }
        guard let product = products.first(where: { $0.slug == remote.slug }),
              let checkout = product.checkouts.first(where: repository) else { return nil }
        return RemoteCounterpart(productID: product.id, productName: product.name, checkout: checkout, byName: true)
    }

    /// What a comparison depends on. Unchanged inputs give the same answer, so the page can read the host every few
    /// seconds without running Git each time.
    public static func key(here: GitSnapshot?, there: RemoteGit?, counterpart: RemoteCounterpart) -> String {
        [counterpart.checkout.id.uuidString, here?.headSHA ?? "-", there?.sha ?? "-",
         "\(here?.changeCount ?? 0)", "\(there?.uncommitted ?? 0)", here?.branch ?? "-", there?.branch ?? "-",
         "\(there?.ahead ?? -1)"].joined(separator: "|")
    }

    /// Compares with this Mac's Git. With `fetch`, a host commit this Mac lacks is fetched once and compared again.
    public static func compare(_ counterpart: RemoteCounterpart, here: GitSnapshot?, there: RemoteGit, git: GitService,
                               fetch: Bool) async -> MachineComparison {
        var result = MachineComparison(position: .unknown, counterpart: counterpart, hereHead: here?.headSHA.map { String($0.prefix(7)) },
                                       hereBranch: here?.isDetached == true ? nil : here?.branch, thereBranch: there.branch,
                                       hereUncommitted: here?.changeCount ?? 0, thereUncommitted: there.uncommitted + (there.conflicted ?? 0),
                                       fetched: false, key: key(here: here, there: there, counterpart: counterpart))
        guard let local = here?.headSHA, let remote = there.sha else { return result }
        if local.lowercased() == remote.lowercased() {
            result.position = .same
            return result
        }
        var relation = await git.compare(local, to: remote, path: counterpart.checkout.path)
        if relation == .notEnoughHistory, fetch {
            result.fetched = true
            if await git.fetch(path: counterpart.checkout.path)?.ok == true {
                relation = await git.compare(local, to: remote, path: counterpart.checkout.path)
            }
        }
        result.position = position(relation, there: there, byName: counterpart.byName)
        return result
    }

    /// Git's answer in this Mac's words. `relation` compares this Mac's commit (left) with the host's (right).
    static func position(_ relation: RevisionComparison, there: RemoteGit, byName: Bool) -> MachineComparison.Position {
        switch relation {
        case .same: .same
        case .ahead(let n): .hereAhead(n)
        case .behind(let n): .thereAhead(n)
        case .diverged(let here, let theirs): .diverged(here: here, there: theirs)
        case .notEnoughHistory:
            if let ahead = there.ahead, ahead > 0 { .notHere(unpushed: ahead) }
            else if byName { .unrelated }
            else { .notHere(unpushed: nil) }
        case .unknown: .unknown
        }
    }
}
