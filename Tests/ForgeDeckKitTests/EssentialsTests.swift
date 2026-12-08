import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct EssentialsTests {
    @Test func theEssentialsAreInTheToolboxAndInstallWithHomebrew() {
        let ids = Toolbox.essentials.map(\.id)
        #expect(Set(ids) == ["ffmpeg", "imagemagick", "jq", "gh", "node", "uv", "pandoc", "poppler", "git-lfs"])
        #expect(ids.allSatisfy { id in Toolbox.catalog.contains { $0.id == id } }, "they show on the Toolbox page")
        #expect(Set(Toolbox.catalog.map(\.id)).count == Toolbox.catalog.count, "no tool is listed twice")
        #expect(Toolbox.essentials.allSatisfy { $0.category == .essentials && $0.executable != nil
            && $0.install == [InstallOption(method: .brew, command: ["brew", "install", $0.id])] })
        #expect(ToolCategory.allCases.first == .essentials)
    }

    @Test func homebrewsInstallerIsDownloadedThenRunWithoutAShellString() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "essentials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = FakeRunner { request in
            let out = request.arguments[request.arguments.firstIndex(of: "-o")! + 1]
            try Data(("#!/bin/bash\n" + String(repeating: "# install\n", count: 200)).utf8).write(to: URL(fileURLWithPath: out))
            return ProcessResult(exitCode: 0, stdout: "", stderr: "")
        }
        let script = try await Homebrew.downloadInstaller(to: folder, runner: good)
        let request = try #require(good.requests.first)
        #expect(request.executable.path == "/usr/bin/curl" && request.arguments.contains("=https")
                && request.arguments.last == Homebrew.installScriptURL.absoluteString)
        #expect(Homebrew.installArguments(script: script).last == script.path && Homebrew.installArguments(script: script).count == 2
                && Homebrew.installArguments(script: script)[0].hasSuffix("bash"))
        // A page that is not the script (an error page, a captive portal) is refused.
        let bad = FakeRunner { request in
            let out = request.arguments[request.arguments.firstIndex(of: "-o")! + 1]
            try Data("<html>sign in to the Wi-Fi</html>".utf8).write(to: URL(fileURLWithPath: out))
            return ProcessResult(exitCode: 0, stdout: "", stderr: "")
        }
        await #expect(throws: (any Error).self) { try await Homebrew.downloadInstaller(to: folder, runner: bad) }
    }
}
