import Foundation

// Homebrew installs the agent essentials. When it is missing, ForgeDeck downloads Homebrew's official install script
// and runs it in a terminal, where the person sees it and types their password. Nothing goes through a shell string:
// the download and the run are each a program with an argument list.

public enum Homebrew {
    public static let installScriptURL = URL(string: "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh")!
    public static let homepage = "https://brew.sh"

    public static func brew(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        ExecutableLocator.find("brew", environment: environment)
    }

    public static var isInstalled: Bool { brew() != nil }

    /// Downloads the install script to `folder` and returns its path. The script is only read and run by bash later.
    public static func downloadInstaller(to folder: URL, runner: any ProcessRunning = SystemProcessRunner()) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "homebrew-install.sh")
        try? FileManager.default.removeItem(at: file)
        let result = try await runner.run(ProcessRequest(executable: URL(fileURLWithPath: "/usr/bin/curl"),
                                                         arguments: ["-fsSL", "--proto", "=https", "--max-time", "60", "-o", file.path, installScriptURL.absoluteString],
                                                         timeout: 90))
        guard result.exitCode == 0, let data = FileManager.default.contents(atPath: file.path), data.count > 1_000,
              isScript(data) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The Homebrew installer could not be downloaded. See \(homepage)."])
        }
        return file
    }

    /// The program and arguments that run the downloaded installer in a terminal.
    /// bash reads the script file; the script is an argument, never a command string.
    public static func installArguments(script: URL) -> [String] {
        [(ExecutableLocator.find("bash")?.path ?? "bash"), script.path]
    }

    /// Homebrew's installer is a bash script. An error page or a captive portal's page is not.
    static func isScript(_ data: Data) -> Bool {
        let first = String(decoding: data.prefix(200), as: UTF8.self).split(separator: "\n").first ?? ""
        return first.hasPrefix("#!") && first.hasSuffix("bash")
    }
}
