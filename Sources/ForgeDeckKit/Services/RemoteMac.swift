import CryptoKit
import Foundation

// Remote Mac: one Mac (the host, say an always-on Mac mini) runs plans; another (the MacBook you test on) sends it
// issues and plan steps. Two layers of trust, both required:
//
// 1. SSH carries every call, with SSHInspector.options: the host key must already be known, nothing prompts, and the
//    private key stays in the user's SSH agent. ForgeDeck runs one fixed remote command, `forgedeck remote serve`,
//    and sends the request on stdin, never in the argument list.
// 2. ForgeDeck pairing on top: the host answers only a Mac it paired with. Pairing needs a one-time code the host
//    shows on its own screen (10 minutes, single use, locked after 5 wrong tries). The paired Mac makes a random
//    256-bit token, kept in its Keychain; the host keeps only the token's SHA-256 hash, so its files hold nothing
//    that can call it. Every call names the device and carries the token, checked in constant time. Revoking a Mac
//    on the host ends its access at once. Only the methods in `allowed` are answered.

/// A Mac that paired with this one and may send it work. Stored on the host; holds a hash, never the token.
public struct PairedMac: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// SHA-256 of the device's token, hex.
    public var tokenHash: String
    public var pairedAt: Date
    public var lastSeen: Date?

    public init(id: UUID, name: String, tokenHash: String, pairedAt: Date = .now) {
        self.id = id
        self.name = name
        self.tokenHash = tokenHash
        self.pairedAt = pairedAt
    }
}

/// The host this Mac sends work to. Stored on the paired Mac; its token lives in the Keychain under `tokenLocator`.
public struct RemoteHostLink: Codable, Hashable, Sendable {
    /// The ssh host or alias, as in `ssh <alias>`.
    public var alias: String
    /// This Mac's id on the host.
    public var deviceID: UUID
    /// The host's own name, as it reported when pairing.
    public var hostName: String
    public var pairedAt: Date

    public init(alias: String, deviceID: UUID, hostName: String, pairedAt: Date = .now) {
        self.alias = alias
        self.deviceID = deviceID
        self.hostName = hostName
        self.pairedAt = pairedAt
    }

    /// The Keychain item that holds this Mac's token for the host.
    public var tokenLocator: String { "remote-mac-token-\(deviceID.uuidString.lowercased())" }
}

/// A one-time pairing code, alive only in the host app's memory.
public struct PairingCode: Sendable, Hashable {
    /// Ten characters from `RemotePairing.alphabet`, shown as XXXXX-XXXXX.
    public var code: String
    public var expires: Date
    public var attemptsLeft: Int

    public var display: String { String(code.prefix(5)) + "-" + String(code.dropFirst(5)) }
}

public enum RemotePairing {
    /// No 0/O, 1/I/L: a code read off one screen and typed on another.
    public static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    public static let length = 10
    public static let lifetime: TimeInterval = 600
    public static let maxAttempts = 5

    public enum Check: Equatable, Sendable {
        case ok
        /// No code is showing on the host.
        case noCode
        case expired
        /// Wrong; this many tries are left before the code stops working.
        case wrong(left: Int)
    }

    /// A fresh code from the system's secure random source (about 49 bits).
    public static func makeCode(now: Date = .now) -> PairingCode {
        var generator = SystemRandomNumberGenerator()
        let code = String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
        return PairingCode(code: code, expires: now.addingTimeInterval(lifetime), attemptsLeft: maxAttempts)
    }

    /// What a person typed, as code characters: case and separators ignored.
    public static func normalize(_ typed: String) -> String {
        String(typed.uppercased().filter { !$0.isWhitespace && $0 != "-" })
    }

    /// Checks a typed code. A match or the last wrong try uses the code up (sets it to nil); a wrong try counts down.
    public static func check(_ typed: String, against current: inout PairingCode?, now: Date = .now) -> Check {
        guard let code = current else { return .noCode }
        guard now < code.expires else { current = nil; return .expired }
        if constantTimeEqual(Array(normalize(typed).utf8), Array(code.code.utf8)) {
            current = nil
            return .ok
        }
        let left = code.attemptsLeft - 1
        current = left > 0 ? PairingCode(code: code.code, expires: code.expires, attemptsLeft: left) : nil
        return .wrong(left: left)
    }

    /// A new device token: 32 random bytes, base64url.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The paired Mac whose id and token match, or nil. The hash compare takes the same time either way.
    public static func authorize(device: UUID, token: String, paired: [PairedMac]) -> PairedMac? {
        guard let mac = paired.first(where: { $0.id == device }), token.count >= 40 else { return nil }
        return constantTimeEqual(Array(hash(token).utf8), Array(mac.tokenHash.utf8)) ? mac : nil
    }

    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    /// A device name as shown on the host: printable, one line, at most 60 characters.
    public static func cleanName(_ name: String) -> String {
        let line = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? "A Mac" : String(line.prefix(60))
    }
}

/// One request from a paired Mac, sent on stdin to `forgedeck remote serve` on the host.
public struct RemoteEnvelope: Codable, Hashable, Sendable {
    public var device: UUID
    /// The device's token. Absent only while pairing, when `pair` carries the token to register.
    public var token: String?
    public var method: String
    public var params: [String: JSONValue]?
    public var pair: Pairing?

    public struct Pairing: Codable, Hashable, Sendable {
        public var code: String
        public var name: String
        public var token: String
        public init(code: String, name: String, token: String) { self.code = code; self.name = name; self.token = token }
    }

    public init(device: UUID, token: String?, method: String, params: [String: JSONValue]? = nil, pair: Pairing? = nil) {
        self.device = device
        self.token = token
        self.method = method
        self.params = params
        self.pair = pair
    }

    /// Pairing asks for this method; every other call must be one of `allowed`.
    public static let pairMethod = "remote.pair"
    /// What a paired Mac may ask the host: read its products and plans, add issues, add plan steps, and unpair itself. Nothing that
    /// starts an agent, runs a command, reads a secret, or deletes.
    public static let allowed: Set<String> = ["remote.hello", "remote.products", "remote.issue.add", "plan.step.add", "remote.unpair"]
    /// The most stdin `remote serve` reads.
    public static let maxBytes = 256 * 1024
}

/// What the host shares about a product with a paired Mac: names and open plans, nothing about secrets or hosts.
public struct RemoteProduct: Codable, Hashable, Sendable, Identifiable {
    public var id: String { slug }
    public var slug: String
    public var name: String
    public var openIssues: Int
    public var plans: [RemotePlan]

    public init(slug: String, name: String, openIssues: Int, plans: [RemotePlan]) {
        self.slug = slug
        self.name = name
        self.openIssues = openIssues
        self.plans = plans
    }

    public static func from(_ product: Product) -> RemoteProduct {
        RemoteProduct(slug: product.slug, name: product.name, openIssues: ProductIssues.openCount(product),
                      plans: (product.plans ?? []).filter { $0.phase == .ready || $0.phase == .executing }.map(RemotePlan.from))
    }
}

public struct RemotePlan: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var phase: String
    public var steps: [Step]

    public struct Step: Codable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var done: Bool
    }

    public static func from(_ plan: FeaturePlan) -> RemotePlan {
        RemotePlan(id: plan.id, name: plan.name, phase: plan.phase.rawValue,
                   steps: plan.steps.filter { !$0.isSkipped }.map { Step(id: $0.id, title: $0.shownTitle, done: $0.isDone) })
    }
}

/// Sends envelopes to the host over SSH. The remote command is fixed; the request goes on stdin.
public struct RemoteMacClient: Sendable {
    public let runner: any ProcessRunning
    public let ssh: URL
    public let timeout: TimeInterval

    public init(runner: any ProcessRunning = SystemProcessRunner(), timeout: TimeInterval = 20) {
        self.runner = runner
        ssh = URL(fileURLWithPath: "/usr/bin/ssh")
        self.timeout = timeout
    }

    public static var command: SSHProbeCommand { SSHProbeCommand.forgeDeckRemote }

    public static func arguments(alias: String) -> [String] { SSHInspector.arguments(alias: alias, command: command) }

    public func call(alias: String, _ envelope: RemoteEnvelope) async -> IPCResponse {
        guard SSHConfig.isValidAlias(alias) else { return .failure("\"\(alias)\" is not a valid SSH host.") }
        guard let body = try? JSONCoding.encoder(pretty: false).encode(envelope) else { return .failure("The request could not be encoded.") }
        let result: ProcessResult
        do {
            result = try await runner.run(ProcessRequest(executable: ssh, arguments: Self.arguments(alias: alias), timeout: timeout,
                                                         stdin: body, maxOutputBytes: 1_000_000))
        } catch {
            return .failure("ssh could not start: \(error.localizedDescription)")
        }
        if result.timedOut { return .failure("\(alias) did not answer in time.") }
        if let response = try? JSONCoding.decoder().decode(IPCResponse.self, from: Data(result.stdout.utf8)) { return response }
        if result.stderr.lowercased().contains("no such file") || result.stderr.contains("command not found") {
            return .failure("\(alias) has no forgedeck command at ~/.local/bin/forgedeck. On that Mac, link it in ForgeDeck › Settings › Command Line.")
        }
        if !result.ok { return .failure(SSHInspector.classify(stderr: result.stderr).1) }
        return .failure("\(alias) gave an answer ForgeDeck could not read.")
    }
}

/// `forgedeck remote serve` on the host: reads one envelope from stdin and hands it to the running app, which alone
/// checks the pairing and the token. The CLI never reads the paired list itself.
public enum RemoteServe {
    public static let ipcMethod = "remote.envelope"

    public static func handle(_ input: Data, send: (IPCRequest) -> IPCResponse?) -> IPCResponse {
        guard input.count <= RemoteEnvelope.maxBytes else { return .failure("The request is too large.") }
        guard let envelope = try? JSONCoding.decoder().decode(RemoteEnvelope.self, from: input) else {
            return .failure("The request is not a ForgeDeck remote request.")
        }
        guard envelope.method == RemoteEnvelope.pairMethod || RemoteEnvelope.allowed.contains(envelope.method) else {
            return .failure("A paired Mac can't ask for \(envelope.method).")
        }
        let request = IPCRequest(method: ipcMethod, params: ["envelope": JSONValue.fromEncodable(envelope)], source: "remote-mac")
        return send(request) ?? .failure("ForgeDeck isn't running on this Mac. Open it, then try again.")
    }
}

/// The SSH setup Remote Mac needs, checked and started from Settings instead of a terminal: on the host, Remote Login
/// and its host key fingerprint; on the sending Mac, an SSH key and a connection that works without a password.
/// Interactive steps (a key passphrase, the other Mac's password, accepting its host key) run in ForgeDeck's own
/// terminal, where the person answers them. ForgeDeck never types a password or accepts a host key itself.
public enum RemoteMacSetup {
    /// The host keys a Mac's SSH server offers, best first.
    public static let hostKeyFiles = ["/etc/ssh/ssh_host_ed25519_key.pub", "/etc/ssh/ssh_host_ecdsa_key.pub", "/etc/ssh/ssh_host_rsa_key.pub"]
    /// The person's own public keys, best first.
    public static let keyNames = ["id_ed25519", "id_ecdsa", "id_rsa"]

    /// The first of the person's SSH key pairs that exists, as the public key's path.
    public static func publicKey(home: String = NSHomeDirectory(), fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        keyNames.map { "\(home)/.ssh/\($0)" }.first { fileExists($0) && fileExists($0 + ".pub") }.map { $0 + ".pub" }
    }

    /// Whether this Mac answers SSH: something listens on port 22 here (`nc -z`, one second).
    public static func remoteLoginIsOn(runner: any ProcessRunning = SystemProcessRunner()) async -> Bool {
        let request = ProcessRequest(executable: URL(fileURLWithPath: "/usr/bin/nc"), arguments: ["-z", "-G", "1", "127.0.0.1", "22"], timeout: 3)
        return (try? await runner.run(request))?.ok == true
    }

    /// This Mac's SSH host key fingerprint ("SHA256:…"), to compare with what the other Mac shows when it connects.
    public static func hostFingerprint(runner: any ProcessRunning = SystemProcessRunner(),
                                       fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) async -> String? {
        guard let file = hostKeyFiles.first(where: fileExists) else { return nil }
        let request = ProcessRequest(executable: URL(fileURLWithPath: "/usr/bin/ssh-keygen"), arguments: ["-lf", file], timeout: 5)
        guard let result = try? await runner.run(request), result.ok else { return nil }
        return fingerprint(in: result.stdout)
    }

    /// The fingerprint in `ssh-keygen -l` output: "256 SHA256:abc… root@mini (ED25519)".
    public static func fingerprint(in output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.hasPrefix("SHA256:") }
    }

    /// Makes a key in the terminal; ssh-keygen asks for a passphrase there.
    public static func createKeyCommand(home: String = NSHomeDirectory(), comment: String) -> [String] {
        ["/usr/bin/ssh-keygen", "-t", "ed25519", "-f", "\(home)/.ssh/id_ed25519", "-C", comment]
    }

    /// Installs the key on the other Mac in the terminal. ssh-copy-id shows the host key fingerprint for the person to
    /// compare and accept, then asks for the other Mac's password once. Nil for an alias that could pass as an option.
    public static func installKeyCommand(publicKey: String, alias: String) -> [String]? {
        guard SSHConfig.isValidAlias(alias), publicKey.hasPrefix("/"), publicKey.hasSuffix(".pub") else { return nil }
        return ["/usr/bin/ssh-copy-id", "-i", publicKey, "-o", "StrictHostKeyChecking=ask", alias]
    }

    /// Where the Mac's Remote Login switch is, in System Settings › General › Sharing.
    public static let sharingSettingsURL = "x-apple.systempreferences:com.apple.Sharing-Settings.extension"
}
