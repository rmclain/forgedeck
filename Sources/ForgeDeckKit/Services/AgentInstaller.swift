import Foundation

// The agents' own install scripts. Each vendor documents `curl … | bash`; ForgeDeck does the same in two steps, so no
// shell string is built: curl saves the script to a file, then the shell runs that file in a terminal, where the
// person sees what it does and answers its questions.

public struct AgentInstaller: Sendable, Hashable {
    /// The agent's executable name, as in `AgentCatalog`.
    public var program: String
    public var script: URL
    /// The shell the vendor pipes the script to: bash or sh.
    public var shell: String
    public var homepage: String

    /// The command the vendor documents, for display and copying.
    public var documentedCommand: String { "curl -fsSL \(script.absoluteString) | \(shell)" }

    public static let all: [AgentInstaller] = [
        AgentInstaller(program: "claude", script: URL(string: "https://claude.ai/install.sh")!, shell: "bash", homepage: "https://claude.com/claude-code"),
        AgentInstaller(program: "codex", script: URL(string: "https://chatgpt.com/codex/install.sh")!, shell: "sh", homepage: "https://developers.openai.com/codex/cli"),
        AgentInstaller(program: "agy", script: URL(string: "https://antigravity.google/cli/install.sh")!, shell: "bash", homepage: "https://antigravity.google/product/antigravity-cli/"),
        AgentInstaller(program: "grok", script: URL(string: "https://grok.com/product/build/install.sh")!, shell: "bash", homepage: "https://grok.com/product/build"),
    ]

    public static func find(_ program: String) -> AgentInstaller? { all.first { $0.program == program } }

    /// Agents that can be installed from here and are not on this Mac.
    public static func missing() -> [AgentInstaller] { all.filter { ExecutableLocator.find($0.program) == nil } }

    public struct DownloadFailed: LocalizedError {
        var name: String, homepage: String
        public init(name: String, homepage: String) { self.name = name; self.homepage = homepage }
        public var errorDescription: String? { "The \(name) installer could not be downloaded. See \(homepage)." }
    }

    /// Saves the script in `folder`. Only HTTPS, redirects included; a page that is not a script is refused.
    public func download(to folder: URL, runner: any ProcessRunning = SystemProcessRunner()) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: "\(program)-install.sh")
        try? FileManager.default.removeItem(at: file)
        let result = try await runner.run(ProcessRequest(
            executable: URL(fileURLWithPath: "/usr/bin/curl"),
            arguments: ["-fsSL", "--proto", "=https", "--proto-redir", "=https", "--max-time", "60", "-o", file.path, script.absoluteString], timeout: 90))
        guard result.ok, let data = FileManager.default.contents(atPath: file.path), Self.isScript(data) else {
            try? FileManager.default.removeItem(at: file)
            throw DownloadFailed(name: AgentCatalog.name(program), homepage: homepage)
        }
        return file
    }

    /// The program and arguments that run the saved script: the script is an argument, never a command string.
    public func arguments(script: URL) -> [String] { [ExecutableLocator.find(shell)?.path ?? shell, script.path] }

    static func isScript(_ data: Data) -> Bool {
        let first = String(decoding: data.prefix(200), as: UTF8.self).split(separator: "\n").first ?? ""
        return data.count > 200 && first.hasPrefix("#!") && first.hasSuffix("sh")
    }
}
