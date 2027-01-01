import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct AgentInstallerTests {
    @Test func theInstallersAreTheVendorsOwn() {
        #expect(AgentInstaller.all.map(\.documentedCommand) == [
            "curl -fsSL https://claude.ai/install.sh | bash",
            "curl -fsSL https://chatgpt.com/codex/install.sh | sh",
            "curl -fsSL https://antigravity.google/cli/install.sh | bash",
            "curl -fsSL https://grok.com/product/build/install.sh | bash",
        ])
        #expect(AgentInstaller.all.allSatisfy { AgentCatalog.spec($0.program) != nil && $0.script.scheme == "https" })
        #expect(AgentCatalog.all.allSatisfy { AgentInstaller.find($0.program) != nil || $0.homepage != nil }, "every agent can be installed or has a page")
    }

    @Test func theScriptIsSavedThenRunAsAFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "agents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func serving(_ body: String, exit: Int32 = 0) -> FakeRunner {
            FakeRunner { request in
                try Data(body.utf8).write(to: URL(fileURLWithPath: request.arguments[request.arguments.firstIndex(of: "-o")! + 1]))
                return ProcessResult(exitCode: exit)
            }
        }
        let script = "#!/bin/sh\n" + String(repeating: "# install\n", count: 50)
        let codex = try #require(AgentInstaller.find("codex"))
        let good = serving(script)
        let file = try await codex.download(to: folder, runner: good)
        let request = try #require(good.requests.first)
        #expect(request.executable.path == "/usr/bin/curl" && request.arguments.last == codex.script.absoluteString)
        #expect(request.arguments.contains("--proto-redir"), "a redirect stays on HTTPS")
        #expect(codex.arguments(script: file).count == 2 && codex.arguments(script: file)[0].hasSuffix("/sh") && codex.arguments(script: file)[1] == file.path)
        // A sign-in page or a download cut off half way is never run.
        await #expect(throws: AgentInstaller.DownloadFailed.self) { try await codex.download(to: folder, runner: serving("<html>" + script)) }
        await #expect(throws: AgentInstaller.DownloadFailed.self) { try await codex.download(to: folder, runner: serving(script, exit: 18)) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite struct HeldInputTests {
    /// Like `codex app-server`: it answers after a moment, and quits as soon as its input ends.
    @Test func inputStaysOpenUntilTheAnswerArrives() async throws {
        let script = "$| = 1; $_ = <STDIN>; select(undef, undef, undef, 0.3); print \"answer\\n\"; my $more = <STDIN>; print defined $more ? \"more\" : \"closed\";"
        let result = try await SystemProcessRunner().run(ProcessRequest(executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script],
                                                                        timeout: 10, stdin: Data("ask\n".utf8), holdStdinUntil: "answer"))
        #expect(result.ok && result.stdout == "answer\nclosed")
    }

    @Test func anAnswerThatNeverComesEndsAtTheTimeout() async throws {
        let result = try await SystemProcessRunner().run(ProcessRequest(executable: URL(fileURLWithPath: "/bin/cat"), timeout: 1,
                                                                        stdin: Data("x".utf8), holdStdinUntil: "never"))
        #expect(result.timedOut)
    }
}
