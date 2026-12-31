import Foundation

// SiteForge (a Mac app that runs local websites in Docker, bundle id org.siteforge.mac) has a
// command line in its app binary. ForgeDeck asks it for its sites and has it run a product's
// folder in place. `siteforge sites` prints no passwords; anything else it prints is never kept.

/// A SiteForge site, as `siteforge sites` lists it.
public struct SiteForgeSite: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// http(s)://<domain>, as SiteForge opens it.
    public var url: String
    /// running or stopped.
    public var status: String
    public var stack: String
    /// The folder of the site's code: the folder it runs in place, or its folder in ~/SiteForge.
    public var codeFolder: String
    /// The folder the site runs in place, or "".
    public var linked: String
    /// owner/repo on GitHub, or "".
    public var repo: String

    public init(id: String, name: String, url: String, status: String, stack: String, codeFolder: String, linked: String = "", repo: String = "") {
        self.id = id
        self.name = name
        self.url = url
        self.status = status
        self.stack = stack
        self.codeFolder = codeFolder
        self.linked = linked
        self.repo = repo
    }

    enum CodingKeys: String, CodingKey {
        case id = "site_id", name, url, status, stack, codeFolder = "code_folder", linked, repo
    }

    public var isRunning: Bool { status == "running" }
    public var runsInPlace: Bool { !linked.isEmpty }
}

public enum SiteForge {
    public static let bundleID = "org.siteforge.mac"
    public static let appName = "SiteForge"
    public static let homepage = "https://github.com/rmclain/siteforge"

    /// SiteForge's command line: `siteforge` on the PATH, or the binary of its app, which is the same program.
    public static func executable(appURL: URL?, environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> URL? {
        if let found = ExecutableLocator.find("siteforge", environment: environment) { return found }
        let apps = [appURL, URL(fileURLWithPath: "/Applications/SiteForge.app"), URL(fileURLWithPath: home).appending(path: "Applications/SiteForge.app")]
        for app in apps.compactMap({ $0 }) {
            let binary = app.appending(path: "Contents/MacOS/SiteForge")
            if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        }
        return nil
    }

    /// The sites in what `siteforge sites` printed, or nil when it is no list of sites. An older
    /// SiteForge without that command prints its whole state, passwords included: that is dropped.
    public static func decodeSites(_ text: String) -> [SiteForgeSite]? {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              data.first == UInt8(ascii: "[") else { return nil }
        return try? JSONDecoder().decode([SiteForgeSite].self, from: data)
    }

    /// A path with `~`, `.`, `..` and symbolic links resolved, for comparing folders.
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The site that runs one of the product's checkouts, or else one made from its repository.
    public static func site(for product: Product, in sites: [SiteForgeSite]) -> SiteForgeSite? {
        let folders = Set(product.checkouts.map { canonical($0.path) })
        if let found = sites.first(where: { folders.contains(canonical($0.linked.isEmpty ? $0.codeFolder : $0.linked)) }) { return found }
        let repos = Set(product.repositories.map { $0.fullName.lowercased() })
        return sites.first { !$0.repo.isEmpty && repos.contains($0.repo.lowercased()) }
    }

    public static func linkArguments(folder: String, name: String) -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["link-folder", folder] + (trimmed.isEmpty ? [] : ["name=\(trimmed)"])
    }

    /// What `link-folder`, `start` and the other site commands answer.
    public struct Answer: Sendable, Equatable {
        public var ok: Bool
        public var message: String
        public var site: SiteForgeSite?

        public init(ok: Bool, message: String, site: SiteForgeSite? = nil) {
            self.ok = ok
            self.message = message
            self.site = site
        }
    }

    private struct RawAnswer: Decodable {
        var ok: Bool
        var message: String?
        var error: String?
        var site: SiteForgeSite?
    }

    /// Reads only `ok`, `message`, `error` and `site`, so nothing else SiteForge prints is kept.
    public static func decodeAnswer(_ text: String, exitCode: Int32) -> Answer {
        let line = text.split(separator: "\n").last { $0.hasPrefix("{") }.map(String.init) ?? ""
        guard let data = line.data(using: .utf8), let raw = try? JSONDecoder().decode(RawAnswer.self, from: data) else {
            return Answer(ok: false, message: exitCode == 0 ? "SiteForge gave no answer ForgeDeck can read. Update SiteForge." : "SiteForge did not finish (exit \(exitCode)).")
        }
        let message = raw.message ?? raw.error ?? (raw.ok ? "Done" : "SiteForge refused")
        return Answer(ok: raw.ok, message: message == "unknown site_id" ? "SiteForge has no such site" : message, site: raw.site)
    }
}

/// Runs SiteForge's command line through `ProcessRunning`.
public struct SiteForgeClient: Sendable {
    public let executable: URL
    let runner: any ProcessRunning

    public init(executable: URL, runner: any ProcessRunning = SystemProcessRunner()) {
        self.executable = executable
        self.runner = runner
    }

    private func run(_ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        try await runner.run(ProcessRequest(executable: executable, arguments: arguments, timeout: timeout))
    }

    /// Every site, or nil when this SiteForge cannot list them without their passwords.
    public func sites() async throws -> [SiteForgeSite]? {
        SiteForge.decodeSites(try await run(["sites"], timeout: 20).stdout)
    }

    /// Makes a site that runs `folder` where it is. SiteForge never moves it.
    public func link(folder: String, name: String) async throws -> SiteForge.Answer {
        let result = try await run(SiteForge.linkArguments(folder: folder, name: name), timeout: 60)
        return SiteForge.decodeAnswer(result.stdout, exitCode: result.exitCode)
    }

    /// Starts the site and waits until it is up. The first start downloads images and installs the app.
    public func start(_ siteID: String) async throws -> SiteForge.Answer {
        let result = try await run(["start", siteID], timeout: 900)
        return result.timedOut ? SiteForge.Answer(ok: false, message: "The site is still starting. See SiteForge for its progress.")
            : SiteForge.decodeAnswer(result.stdout, exitCode: result.exitCode)
    }
}
