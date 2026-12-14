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
        for method in ["terminal.send", "plan.start", "agent.start", "issue.done", "secrets.read"] {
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
