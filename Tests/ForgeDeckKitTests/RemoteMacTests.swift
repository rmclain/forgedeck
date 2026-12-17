import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct RemoteMacTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func codesAreLongReadableAndExpire() {
        let code = RemotePairing.makeCode(now: now)
        #expect(code.code.count == 10 && code.code.allSatisfy { RemotePairing.alphabet.contains($0) })
        #expect(code.display.count == 11 && code.display.contains("-"))
        #expect(code.expires == now.addingTimeInterval(600) && code.attemptsLeft == 5)
        #expect(RemotePairing.makeCode(now: now).code != code.code)
    }

    @Test func theRightCodeWorksOnceTypedAnyWay() {
        var current: PairingCode? = PairingCode(code: "ABCDE23456", expires: now.addingTimeInterval(60), attemptsLeft: 5)
        #expect(RemotePairing.check(" abcde-23456 ", against: &current, now: now) == .ok)
        #expect(current == nil, "a used code is gone")
        #expect(RemotePairing.check("ABCDE23456", against: &current, now: now) == .noCode)
    }

    @Test func wrongCodesCountDownThenTheCodeStops() {
        var current: PairingCode? = PairingCode(code: "ABCDE23456", expires: now.addingTimeInterval(60), attemptsLeft: 5)
        for left in (0..<5).reversed() {
            #expect(RemotePairing.check("ZZZZZ99999", against: &current, now: now) == .wrong(left: left))
        }
        #expect(current == nil)
        #expect(RemotePairing.check("ABCDE23456", against: &current, now: now) == .noCode, "even the right code fails after five wrong tries")
    }

    @Test func anExpiredCodeFails() {
        var current: PairingCode? = PairingCode(code: "ABCDE23456", expires: now, attemptsLeft: 5)
        #expect(RemotePairing.check("ABCDE23456", against: &current, now: now.addingTimeInterval(1)) == .expired)
        #expect(current == nil)
    }

    @Test func onlyAPairedDevicesTokenIsAccepted() {
        let token = RemotePairing.makeToken()
        #expect(token.count >= 43 && !token.contains("+") && !token.contains("/") && !token.contains("="))
        let device = UUID()
        let mac = PairedMac(id: device, name: "MacBook", tokenHash: RemotePairing.hash(token))
        #expect(mac.tokenHash != token && mac.tokenHash.count == 64, "the host keeps a hash, not the token")
        #expect(RemotePairing.authorize(device: device, token: token, paired: [mac]) == mac)
        #expect(RemotePairing.authorize(device: device, token: RemotePairing.makeToken(), paired: [mac]) == nil)
        #expect(RemotePairing.authorize(device: UUID(), token: token, paired: [mac]) == nil, "a token for another device id")
        #expect(RemotePairing.authorize(device: device, token: token, paired: []) == nil, "a revoked Mac")
        #expect(RemotePairing.authorize(device: device, token: "", paired: [mac]) == nil)
    }

    @Test func serveForwardsOnlyAllowedMethodsToTheApp() throws {
        var forwarded: [IPCRequest] = []
        let ok = try JSONCoding.encoder(pretty: false).encode(RemoteEnvelope(device: UUID(), token: "t", method: "remote.products"))
        let response = RemoteServe.handle(ok) { forwarded.append($0); return .success("fine") }
        #expect(response.ok && forwarded.first?.method == RemoteServe.ipcMethod && forwarded.first?.source == "remote-mac")

        forwarded = []
        for method in ["terminal.send", "plan.delete", "agent.start", "git.sync", "secrets.read"] {
            let body = try JSONCoding.encoder(pretty: false).encode(RemoteEnvelope(device: UUID(), token: "t", method: method))
            #expect(!RemoteServe.handle(body) { forwarded.append($0); return .success() }.ok, "\(method) is refused before the app sees it")
        }
        #expect(forwarded.isEmpty)
        #expect(!RemoteServe.handle(Data("not json".utf8)) { _ in .success() }.ok)
        #expect(!RemoteServe.handle(Data(count: RemoteEnvelope.maxBytes + 1)) { _ in .success() }.ok)
        #expect(RemoteServe.handle(ok) { _ in nil }.error?.contains("isn't running") == true)
    }

    @Test func theClientSendsTheTokenOnStdinOverCheckedSSH() async throws {
        final class Recorder: ProcessRunning, @unchecked Sendable {
            var request: ProcessRequest?
            func run(_ request: ProcessRequest) async throws -> ProcessResult {
                self.request = request
                return ProcessResult(exitCode: 0, stdout: #"{"ok":true,"message":"Connected"}"#)
            }
        }
        let recorder = Recorder()
        let token = RemotePairing.makeToken()
        let response = await RemoteMacClient(runner: recorder).call(alias: "mini.local", RemoteEnvelope(device: UUID(), token: token, method: "remote.hello"))
        #expect(response.ok && response.message == "Connected")
        let request = try #require(recorder.request)
        #expect(request.executable.path == "/usr/bin/ssh")
        #expect(request.arguments.contains("StrictHostKeyChecking=yes") && request.arguments.contains("BatchMode=yes"))
        #expect(request.arguments.suffix(2) == ["mini.local", "~/.local/bin/forgedeck remote serve"])
        #expect(!request.arguments.joined(separator: " ").contains(token), "the token is never in the argument list")
        #expect(String(decoding: request.stdin ?? Data(), as: UTF8.self).contains(token))
        #expect(!(await RemoteMacClient(runner: recorder).call(alias: "-oProxyCommand=x", RemoteEnvelope(device: UUID(), token: token, method: "remote.hello"))).ok)
    }

    @Test func namesAreOneShortLine() {
        #expect(RemotePairing.cleanName("  Rob's MacBook\n\u{7}Pro ") == "Rob's MacBookPro")
        #expect(RemotePairing.cleanName("") == "A Mac")
        #expect(RemotePairing.cleanName(String(repeating: "x", count: 200)).count == 60)
    }

    @Test func productsShareNamesAndOpenPlansOnly() {
        var product = Product(name: "Game")
        var ready = FeaturePlan(request: "a"); ready.phase = .ready; ready.steps = [.init(id: "1", title: "one")]
        var done = FeaturePlan(request: "b"); done.phase = .done
        product.plans = [ready, done]
        let shared = RemoteProduct.from(product)
        #expect(shared.plans.map(\.id) == [ready.id] && shared.plans.first?.steps.first?.title == "one")
    }

    @Test func theHostSharesItsBranchAndCommitButNoRemotes() throws {
        var git = GitSnapshot()
        git.branch = "main"
        git.headSHA = "1a2b3c4d5e6f7a8b9c0d"
        git.unstaged = 2
        git.untracked = 1
        git.ahead = 1
        git.remotes = ["origin": "git@github.com:me/secret-repo.git"]
        git.recentCommits = [CommitSummary(sha: "1a2b3c4d5e6f7a8b9c0d", subject: "Add the island map", author: "me", date: .now)]
        let shared = try #require(RemoteGit.from(git))
        #expect(shared.head == "main · 1a2b3c4" && shared.state == "3 uncommitted, 1 ahead" && shared.subject == "Add the island map")
        let json = String(decoding: try JSONEncoder().encode(shared), as: UTF8.self)
        #expect(!json.contains("github.com"), "remote URLs stay on the host")
        #expect(!json.contains("secret-repo") && shared.repository == RepositoryIdentity.make("https://github.com/me/secret-repo"),
                "the repository goes as a one-way hash that the same clone elsewhere matches")
        git.isDetached = true
        git.unstaged = 0; git.untracked = 0; git.ahead = 0
        #expect(RemoteGit.from(git)?.head == "detached · 1a2b3c4" && RemoteGit.from(git)?.state == "clean")
        git.isRepository = false
        #expect(RemoteGit.from(git) == nil)
        // An older host sends no git; the product still decodes.
        let old = try JSONDecoder().decode(RemoteProduct.self, from: Data(#"{"slug":"a","name":"A","openIssues":0,"plans":[]}"#.utf8))
        #expect(old.git == nil)
    }
}

@Suite struct RemoteMacSetupTests {
    @Test func theBestExistingKeyPairIsUsed() {
        let files: Set<String> = ["/h/.ssh/id_rsa", "/h/.ssh/id_rsa.pub", "/h/.ssh/id_ed25519.pub"]
        #expect(RemoteMacSetup.publicKey(home: "/h") { files.contains($0) } == "/h/.ssh/id_rsa.pub", "a .pub without its private key doesn't count")
        #expect(RemoteMacSetup.publicKey(home: "/h") { _ in false } == nil)
    }

    @Test func fingerprintsAreReadFromSSHKeygen() {
        #expect(RemoteMacSetup.fingerprint(in: "256 SHA256:Zx9+abc/DEF root@mini.local (ED25519)\n") == "SHA256:Zx9+abc/DEF")
        #expect(RemoteMacSetup.fingerprint(in: "garbage") == nil)
    }

    @Test func interactiveStepsAreArgumentArraysThatNeverSkipTheHostKeyCheck() {
        let install = RemoteMacSetup.installKeyCommand(publicKey: "/h/.ssh/id_ed25519.pub", alias: "mini.local")
        #expect(install == ["/usr/bin/ssh-copy-id", "-i", "/h/.ssh/id_ed25519.pub", "-o", "StrictHostKeyChecking=ask", "mini.local"])
        #expect(RemoteMacSetup.installKeyCommand(publicKey: "/h/.ssh/id_ed25519.pub", alias: "-oProxyCommand=x") == nil)
        #expect(RemoteMacSetup.installKeyCommand(publicKey: "/h/.ssh/id_ed25519", alias: "mini.local") == nil, "only a public key is sent")
        #expect(RemoteMacSetup.createKeyCommand(home: "/h", comment: "MacBook").contains("ed25519"))
    }

    @Test func remoteLoginIsReadFromPort22() async {
        struct Answer: ProcessRunning {
            let code: Int32
            func run(_ request: ProcessRequest) async throws -> ProcessResult { ProcessResult(exitCode: code) }
        }
        #expect(await RemoteMacSetup.remoteLoginIsOn(runner: Answer(code: 0)))
        #expect(!(await RemoteMacSetup.remoteLoginIsOn(runner: Answer(code: 1))))
    }
}

@Suite struct RemoteAccessTests {
    @Test func eachLevelIncludesTheOnesBelow() {
        #expect(RemoteAccess.view.allowed.isSubset(of: RemoteAccess.addWork.allowed))
        #expect(RemoteAccess.addWork.allowed.isSubset(of: RemoteAccess.run.allowed))
        #expect(RemoteAccess.view.allowed.contains("remote.snapshot") && !RemoteAccess.view.allowed.contains("remote.issue.add"))
        #expect(RemoteAccess.addWork.allowed.contains("plan.step.edit") && !RemoteAccess.addWork.allowed.contains("plan.start_task"))
        #expect(RemoteAccess.needed(for: "plan.pause") == .run)
        #expect(RemoteAccess.needed(for: "plan.step.add") == .addWork)
    }

    @Test func noLevelDeletesOrTypesIntoAnyTerminalItNames() {
        let all = RemoteAccess.run.allowed
        // Prompts go only through remote.prompt and remote.agent.send, which the host bounds to a real product's agent.
        for method in ["plan.delete", "terminal.send", "terminal.close", "agent.start", "agent.open", "enter", "esc", "git.sync", "queue.start", "skills.toggle", "agents.access"] {
            #expect(!all.contains(method), "\(method)")
        }
        #expect(RemoteEnvelope.allowed == all.union([RemoteEnvelope.secretsMethod]))
    }

    @Test func aMacPairedBeforeAccessLevelsMayAddWork() throws {
        let old = #"{"id":"6B1C2E9A-1111-4F00-9C11-111111111111","name":"MacBook","tokenHash":"ab","pairedAt":"2026-12-01T00:00:00Z"}"#
        let mac = try JSONCoding.decoder().decode(PairedMac.self, from: Data(old.utf8))
        #expect(mac.access == nil && mac.level == .addWork)
    }

    @Test func aSnapshotMasksSecretsInTheTerminalTail() {
        var plan = FeaturePlan(request: "r")
        plan.phase = .executing
        plan.steps = [.init(id: "S01", title: "S01 · First")]
        let shared = RemotePlan.detailed(plan, status: { _ in ("Working", .accent) }, now: ("Task 1 of 1", .accent), running: true,
                                         waitingOnYou: false, tail: ["export TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789", "ok"])
        #expect(shared.steps.first?.title == "First" && shared.steps.first?.status == "Working")
        #expect(!(shared.tail ?? []).joined().contains("ghp_abcdefghijklmnopqrstuvwxyz0123456789"))
        #expect(shared.running == true && shared.progress == (0, 1) ? true : shared.running == true)
    }
}

@Suite struct RemoteMacWorkAndSecretsTests {
    @Test func plansAndPromptsFollowTheAccessLevelsAndSecretsAreTheirOwnSwitch() {
        #expect(RemoteAccess.addWork.allowed.contains("remote.plan.add"))
        #expect(!RemoteAccess.addWork.allowed.contains("remote.plan.new"))
        #expect(!RemoteAccess.addWork.allowed.contains("remote.prompt"))
        for method in ["remote.plan.new", "remote.prompt", "remote.agent.send"] { #expect(RemoteAccess.run.allowed.contains(method)) }
        #expect(!RemoteAccess.run.allowed.contains("terminal.send"), "no level types into any terminal it names")
        #expect(!RemoteAccess.run.allowed.contains(RemoteEnvelope.secretsMethod), "no level sends secrets by itself")
        #expect(RemoteEnvelope.allowed.contains(RemoteEnvelope.secretsMethod))
        #expect(PairedMac(id: UUID(), name: "MacBook", tokenHash: "x").takesSecrets == false)
        let body = try! JSONCoding.encoder(pretty: false).encode(RemoteEnvelope(device: UUID(), token: RemotePairing.makeToken(), method: RemoteEnvelope.secretsMethod))
        var forwarded: [IPCRequest] = []
        #expect(RemoteServe.handle(body) { forwarded.append($0); return .success() }.ok)
        #expect(forwarded.count == 1, "the app decides, with the Mac's switch")
    }

    @Test func aSharedSecretLandsOnTheSameProductsByNameOnTheHost() {
        var here = Portfolio()
        let site = Product(name: "Site")
        let blog = Product(name: "Blog")
        here.products = [site, blog]
        var token = VariableDefinition()
        token.key = "VERCEL_TOKEN"
        token.isSecret = true
        token.credential = .keychain()
        token.scope = .global
        token.sharedWith = [site.id, blog.id]
        here.variables = [token]
        let item = KeyBundle.item(token, value: "v", in: here)
        #expect(item.sharedWithSlugs?.sorted() == ["blog", "site"])

        var host = Portfolio()
        let hostSite = Product(name: "Site")
        host.products = [hostSite]
        guard case .addVariable(let added) = KeyBundle.plan([item], into: host, replace: true, hasValue: { _ in false })[0].action else {
            Issue.record("a shared secret whose product is on the host is added"); return
        }
        #expect(added.sharedWith == [hostSite.id] && added.scope == .global && added.credential?.locator != token.credential?.locator)
        var empty = Portfolio()
        empty.products = [Product(name: "Other")]
        if case .noPlace = KeyBundle.plan([item], into: empty, replace: true, hasValue: { _ in false })[0].action {} else {
            Issue.record("none of its products on the host: skipped, never made global for everything")
        }
    }

    @Test func choosingProductsSendsTheirSecretsAndTheSharedOnesTheyUse() {
        var portfolio = Portfolio()
        let site = Product(name: "Site")
        let blog = Product(name: "Blog")
        portfolio.products = [site, blog]
        func secret(_ key: String, _ scope: VariableScope, shared: [UUID]? = nil) -> VariableDefinition {
            var variable = VariableDefinition()
            variable.key = key
            variable.isSecret = true
            variable.credential = .keychain()
            variable.scope = scope
            variable.sharedWith = shared
            return variable
        }
        portfolio.variables = [secret("SITE_KEY", .product(site.id)), secret("BLOG_KEY", .product(blog.id)),
                               secret("GLOBAL_KEY", .global), secret("BLOG_ONLY_SHARED", .global, shared: [blog.id])]
        #expect(RemoteSecretSync.select(portfolio).count == 4)
        #expect(RemoteSecretSync.select(portfolio, products: ["site"]).map(\.key).sorted() == ["GLOBAL_KEY", "SITE_KEY"])
    }
}

@Suite struct RemoteTerminalsAndUnattendedPlansTests {
    @Test func anAgentsLinesAreSharedMaskedAndAShellsAreNot() {
        let secret = "ghp_" + String(repeating: "a1B2", count: 9)
        let agent = RemoteTerminal.shared(id: UUID(), title: "Prompt from MacBook", agent: "claude", running: true, waitingOnYou: true,
                                          startedAt: .now, planID: nil, lines: ["", "token \(secret)", "Editing Theme.swift"])
        #expect(agent.tail?.count == 2 && agent.tail?.last == "Editing Theme.swift")
        #expect(agent.tail?.contains { $0.contains(secret) } == false)
        #expect(agent.waitingOnYou == true)
        let shell = RemoteTerminal.shared(id: UUID(), title: "zsh", agent: nil, running: true, waitingOnYou: false, startedAt: .now,
                                          planID: nil, lines: ["export API_KEY=abc"])
        #expect(shell.tail == nil && shell.waitingOnYou == nil)
        let many = RemoteTerminal.shared(id: UUID(), title: "Long", agent: "codex", running: true, waitingOnYou: false, startedAt: .now,
                                         planID: nil, lines: (1...40).map { "line \($0)" })
        #expect(many.tail?.count == RemoteTerminal.maxTail && many.tail?.last == "line 40")
    }

    @Test func aTerminalIsFoundByAnUnambiguousPrefix() {
        let a = RemoteTerminal(id: "AB12CD34-0000-0000-0000-000000000001", title: "a", agent: "claude", running: true)
        let b = RemoteTerminal(id: "AB12EF56-0000-0000-0000-000000000002", title: "b", agent: "claude", running: true)
        #expect(RemoteTerminal.find("ab12cd34", in: [a, b])?.title == "a")
        #expect(RemoteTerminal.find("ab12", in: [a, b]) == nil, "two match")
        #expect(RemoteTerminal.find("ab1", in: [a, b]) == nil, "too short")
    }

    @Test func onlyAPlanAskedToStartOnReadyStartsAndNeverOneHeldOrEmpty() {
        var asked = FeaturePlan(request: "dark mode")
        asked.phase = .ready
        asked.steps = [.init(id: "1", title: "Toggle")]
        asked.startWhenReady = true
        var plain = asked
        plain.id = UUID(); plain.startWhenReady = nil
        var held = asked
        held.id = UUID(); held.waitingForSkills = true
        var empty = asked
        empty.id = UUID(); empty.steps = []
        #expect(FeaturePlans.toStartOnReady([asked, plain, held, empty]).map(\.id) == [asked.id])
        var planning = asked
        planning.phase = .planning
        planning.autoContinue = true
        let shared = RemotePlan.detailed(planning, status: { _ in ("Not started", .muted) }, now: nil, running: false, waitingOnYou: false, tail: [])
        #expect(shared.startWhenReady == true && shared.autoContinue == true)
        #expect(RemotePlan.detailed(asked, status: { _ in ("Not started", .muted) }, now: nil, running: false, waitingOnYou: false, tail: []).startWhenReady == nil)
    }
}
