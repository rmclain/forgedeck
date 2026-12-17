import CryptoKit
import Foundation

// Remote Mac: offload work to any other Mac you own. One Mac (the host) runs plans and agents; another sends it
// issues, plans, prompts, secrets, and whole projects. Two layers of trust, both required:
//
// 1. SSH carries every call, with SSHInspector.options: the host key must already be known, nothing prompts, and the
//    private key stays in the user's SSH agent. ForgeDeck runs two fixed remote commands, `forgedeck remote serve`
//    and `forgedeck remote receive` (a transferred project, ProjectTransfer), and sends the request on stdin, never in
//    the argument list.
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
    /// What the host lets this Mac do. nil: Add work, what pairing allowed before access levels.
    public var access: RemoteAccess?
    /// The host lets this Mac send it secrets, which go into the host's Keychain. Off unless turned on there.
    public var acceptsSecrets: Bool?

    public init(id: UUID, name: String, tokenHash: String, pairedAt: Date = .now, access: RemoteAccess? = nil) {
        self.id = id
        self.name = name
        self.tokenHash = tokenHash
        self.pairedAt = pairedAt
        self.access = access
    }

    public var level: RemoteAccess { access ?? .addWork }
    public var takesSecrets: Bool { acceptsSecrets == true }
}

/// How much a paired Mac may do on the host, chosen on the host. Each level includes the ones before it. None of them
/// reads a secret, deletes a plan or product, runs a production or remote-write action, or types into a shell: Run
/// plans may start an agent with a prompt and type into one of a product's running agents, never into a shell.
/// Sending secrets to the host is a separate switch on the host (`PairedMac.acceptsSecrets`).
public enum RemoteAccess: String, Codable, CaseIterable, Sendable, Comparable {
    /// See products, plans, tasks, issues, and what running agents print.
    case view
    /// Also add and change issues and plan steps.
    case addWork
    /// Also start, pause, resume, and restart plans and tasks, answer a waiting agent, and run approved local actions.
    case run

    public var title: String {
        switch self {
        case .view: "See only"
        case .addWork: "Add work"
        case .run: "Run plans"
        }
    }

    public var summary: String {
        switch self {
        case .view: "Sees products, plans, tasks, issues, terminals, and what agents print."
        case .addWork: "Also adds issues, plans, and plan steps."
        case .run: "Also starts, pauses, and restarts plans and tasks, has agents draft plans and run them unattended, sends prompts to agents, answers waiting agents, runs approved local actions, and receives projects transferred from that Mac."
        }
    }

    /// The methods this level may call, on top of the levels below it.
    public var methods: Set<String> {
        switch self {
        case .view: ["remote.hello", "remote.products", "remote.snapshot", "remote.unpair"]
        case .addWork: ["remote.issue.add", "remote.plan.add", "plan.step.add", "plan.step.edit", "plan.step.move", "plan.step.remove"]
        case .run: ["plan.approve", "plan.start", "plan.start_task", "plan.pause", "plan.resume", "plan.restart", "plan.mark_done",
                    "plan.set_auto_continue", "plan.send_back", "issue.plan", "issue.done", "terminal.reply", "action.run",
                    "remote.plan.new", "remote.prompt", "remote.agent.send", ProjectTransfer.beginMethod]
        }
    }

    /// Everything this level may call.
    public var allowed: Set<String> { Self.allCases.filter { $0 <= self }.reduce(into: Set()) { $0.formUnion($1.methods) } }

    /// The level that first allows a method, for the refusal.
    public static func needed(for method: String) -> RemoteAccess? { allCases.first { $0.methods.contains(method) } }

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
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
    /// Secrets a paired Mac sends; the host takes them only when it turned that on for the Mac.
    public static let secretsMethod = "remote.secrets.put"
    /// Every method any access level allows, and sending secrets. The host then checks the calling Mac's own level.
    public static let allowed: Set<String> = RemoteAccess.run.allowed.union([secretsMethod])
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
    /// Filled by remote.snapshot; nil from remote.products and from an older host.
    public var status: String?
    public var tone: Tone?
    public var waiting: [String]?
    public var issues: [RemoteIssue]?
    public var actions: [String]?
    /// The host's own name for this product's group in its sidebar.
    public var group: String?
    /// The product's terminals on the host, newest first. Filled by remote.snapshot from a host on 0.30 or later.
    public var terminals: [RemoteTerminal]?
    /// Where the host's checkout stands: branch, commit, and uncommitted changes. nil from a host before 0.30.2.
    public var git: RemoteGit?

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

    /// The plan an agent works on now, or the first one approved.
    public var activePlan: RemotePlan? {
        let running = plans.filter { $0.phase == "executing" }
        return running.first { $0.running == true } ?? running.first
    }
}

/// Where a product's checkout on the host stands. Branch, commit, and counts only: no remote URLs and no folder paths.
public struct RemoteGit: Codable, Hashable, Sendable {
    /// Which repository it is, as a one-way hash of its origin URL (`RepositoryIdentity`), so the paired Mac can find
    /// the same project without learning the URL. nil with no remote, or from a host older than 0.30.4.
    public var repository: String?
    public var branch: String?
    public var detached: Bool?
    /// The full commit id, for copying.
    public var sha: String?
    /// The last commit's subject, masked for anything shaped like a secret.
    public var subject: String?
    public var committedAt: Date?
    public var ahead: Int?
    public var behind: Int?
    public var uncommitted: Int
    public var conflicted: Int?
    public var observedAt: Date?

    public init(repository: String? = nil, branch: String?, detached: Bool? = nil, sha: String?, subject: String? = nil, committedAt: Date? = nil,
                ahead: Int? = nil, behind: Int? = nil, uncommitted: Int = 0, conflicted: Int? = nil, observedAt: Date? = nil) {
        self.repository = repository; self.branch = branch; self.detached = detached; self.sha = sha; self.subject = subject; self.committedAt = committedAt
        self.ahead = ahead; self.behind = behind; self.uncommitted = uncommitted; self.conflicted = conflicted; self.observedAt = observedAt
    }

    /// What the host's Git reading of the primary checkout shares. nil when the folder is missing or not a repository.
    public static func from(_ git: GitSnapshot?) -> RemoteGit? {
        guard let git, git.available, git.isRepository else { return nil }
        let head = git.recentCommits.first { $0.sha == git.headSHA } ?? (git.headSHA == nil ? nil : git.recentCommits.first)
        let subject = head.map { Redactor().redact(String($0.subject.prefix(120))) }.flatMap { $0.isEmpty ? nil : $0 }
        return RemoteGit(repository: RepositoryIdentity.of(git), branch: git.isDetached ? nil : git.branch, detached: git.isDetached ? true : nil, sha: git.headSHA,
                         subject: subject, committedAt: head?.date, ahead: git.ahead, behind: git.behind,
                         uncommitted: git.staged + git.unstaged + git.untracked, conflicted: git.conflicted > 0 ? git.conflicted : nil,
                         observedAt: git.observedAt)
    }

    public var shortSHA: String? { sha.map { String($0.prefix(7)) } }

    /// "main · 1a2b3c4", or "detached · 1a2b3c4".
    public var head: String {
        let name = detached == true ? "detached" : (branch ?? "no branch")
        return shortSHA.map { "\(name) · \($0)" } ?? name
    }

    /// Words for the state, like "clean", "3 uncommitted", or "2 ahead, 1 behind".
    public var state: String {
        var parts: [String] = []
        if let conflicted, conflicted > 0 { parts.append("\(conflicted) conflicted") }
        if uncommitted > 0 { parts.append("\(uncommitted) uncommitted") }
        if let ahead, ahead > 0 { parts.append("\(ahead) ahead") }
        if let behind, behind > 0 { parts.append("\(behind) behind") }
        return parts.isEmpty ? "clean" : parts.joined(separator: ", ")
    }
}

/// One of a product's terminals on the host. An agent's terminal carries its last lines, masked for anything shaped
/// like a secret; a shell's carries only its title, since what a shell prints is not the paired Mac's to read.
public struct RemoteTerminal: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// The agent's program (`claude`, `codex`, ...), nil for a shell or a command.
    public var agent: String?
    public var running: Bool
    public var waitingOnYou: Bool?
    public var startedAt: Date?
    /// The plan whose task runs in it.
    public var planID: UUID?
    public var tail: [String]?

    public init(id: String, title: String, agent: String?, running: Bool, waitingOnYou: Bool? = nil, startedAt: Date? = nil,
                planID: UUID? = nil, tail: [String]? = nil) {
        self.id = id; self.title = title; self.agent = agent; self.running = running; self.waitingOnYou = waitingOnYou
        self.startedAt = startedAt; self.planID = planID; self.tail = tail
    }

    public static let maxTail = 14
    /// The most terminals a snapshot lists per product.
    public static let maxPerProduct = 12

    /// A terminal as the paired Mac sees it: an agent's last lines masked, a shell's not sent.
    public static func shared(id: UUID, title: String, agent: String?, running: Bool, waitingOnYou: Bool, startedAt: Date,
                              planID: UUID?, lines: [String]) -> RemoteTerminal {
        let redactor = Redactor()
        let tail = agent == nil ? nil : lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(maxTail)
            .map { redactor.redact(String($0.prefix(240))) }
        return RemoteTerminal(id: id.uuidString, title: redactor.redact(String(title.prefix(80))), agent: agent, running: running,
                              waitingOnYou: waitingOnYou ? true : nil, startedAt: startedAt, planID: planID,
                              tail: tail.flatMap { $0.isEmpty ? nil : Array($0) })
    }

    /// The terminal a short or full id names, among a product's.
    public static func find(_ id: String, in terminals: [RemoteTerminal]) -> RemoteTerminal? {
        let wanted = id.lowercased()
        guard wanted.count >= 4 else { return nil }
        let matches = terminals.filter { $0.id.lowercased().hasPrefix(wanted) }
        return matches.count == 1 ? matches[0] : nil
    }
}

public struct RemoteIssue: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String?
    public var addedAt: Date?
    public init(id: String, title: String, detail: String? = nil, addedAt: Date? = nil) {
        self.id = id; self.title = title; self.detail = detail; self.addedAt = addedAt
    }
}

/// Everything a paired Mac shows of its host in one answer.
public struct RemoteMacSnapshot: Codable, Hashable, Sendable {
    public var hostName: String
    public var access: RemoteAccess
    public var products: [RemoteProduct]
    public var at: Date
    public init(hostName: String, access: RemoteAccess, products: [RemoteProduct], at: Date = .now) {
        self.hostName = hostName; self.access = access; self.products = products; self.at = at
    }
}

public struct RemotePlan: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var phase: String
    public var steps: [Step]
    /// Filled by remote.snapshot.
    public var summary: String?
    public var now: String?
    public var nowTone: Tone?
    /// An agent works on it now.
    public var running: Bool?
    public var waitingOnYou: Bool?
    public var autoContinue: Bool?
    /// Still being written, and starts on its own once it is ready.
    public var startWhenReady: Bool?
    /// The last lines the running task's terminal printed, with secrets masked.
    public var tail: [String]?
    public var finishedAt: Date?

    public struct Step: Codable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var done: Bool
        public var status: String?
        public var tone: Tone?
        public var detail: String?
        public init(id: String, title: String, done: Bool, status: String? = nil, tone: Tone? = nil, detail: String? = nil) {
            self.id = id; self.title = title; self.done = done; self.status = status; self.tone = tone; self.detail = detail
        }
    }

    public var progress: (done: Int, total: Int) { (steps.filter(\.done).count, steps.count) }

    public init(id: UUID, name: String, phase: String, steps: [Step]) {
        self.id = id; self.name = name; self.phase = phase; self.steps = steps
    }

    public static let maxTail = 8

    public static func from(_ plan: FeaturePlan) -> RemotePlan {
        RemotePlan(id: plan.id, name: plan.name, phase: plan.phase.rawValue,
                   steps: plan.steps.filter { !$0.isSkipped }.map { Step(id: $0.id, title: $0.shownTitle, done: $0.isDone) })
    }

    /// The plan for remote.snapshot: steps with their status words, the agent's line, and the terminal's last lines,
    /// each masked for anything shaped like a secret.
    public static func detailed(_ plan: FeaturePlan, status: (FeaturePlan.Step) -> (String, Tone), now: (String, Tone)?,
                                running: Bool, waitingOnYou: Bool, tail: [String]) -> RemotePlan {
        let redactor = Redactor()
        var made = RemotePlan(id: plan.id, name: plan.name, phase: plan.phase.rawValue, steps: plan.steps.filter { !$0.isSkipped }.map { step in
            let (words, tone) = status(step)
            return Step(id: step.id, title: redactor.redact(step.shownTitle), done: step.isDone, status: words, tone: tone,
                        detail: step.detail.map { redactor.redact(String($0.prefix(600))) })
        })
        made.summary = plan.summary.map { redactor.redact(String($0.prefix(600))) }
        made.now = now.map { redactor.redact($0.0) }
        made.nowTone = now?.1
        made.running = running
        made.waitingOnYou = waitingOnYou
        made.autoContinue = plan.autoContinue
        made.startWhenReady = plan.phase == .planning && plan.startWhenReady == true ? true : nil
        made.tail = tail.isEmpty ? nil : tail.suffix(maxTail).map { redactor.redact(String($0.prefix(240))) }
        made.finishedAt = plan.phase == .done ? plan.finishedAt : nil
        return made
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

/// Secrets sent to the paired host. The sending Mac reads each value from its Keychain after Touch ID and sends it in
/// the request body over SSH; the host writes it into its own Keychain and keeps names only in its files and audit log.
/// Products are matched by slug; one the host doesn't have is skipped and named.
public enum RemoteSecretSync {
    /// The Keychain secrets to send: every product's (not demo ones), or the products named plus the Global,
    /// Organization, and Shared secrets they use.
    public static func select(_ portfolio: Portfolio, products slugs: [String]? = nil) -> [VariableDefinition] {
        let candidates = KeyBundle.exportable(portfolio).variables
        guard let slugs, !slugs.isEmpty else { return candidates }
        let chosen = slugs.compactMap(portfolio.product(slug:))
        let ids = Set(chosen.map(\.id))
        return candidates.filter { variable in
            if let owner = variable.scope.productID { return ids.contains(owner) }
            return chosen.contains { product in
                guard variable.isShared(with: product.id) else { return false }
                if case .organization(let id) = variable.scope { return product.organizationID == id }
                return true
            }
        }
    }

    public struct Outcome: Codable, Sendable, Equatable {
        public var stored: [String] = []
        public var kept: [String] = []
        public var skipped: [String] = []
        public var failed: [String] = []
        public init() {}

        public var summary: String {
            var parts = ["Stored \(stored.count) secret\(stored.count == 1 ? "" : "s")"]
            if !kept.isEmpty { parts.append("kept \(kept.count) already set there") }
            if !skipped.isEmpty { parts.append("skipped \(skipped.count): " + skipped.joined(separator: "; ")) }
            if !failed.isEmpty { parts.append("the Keychain refused " + failed.joined(separator: ", ")) }
            return parts.joined(separator: ", ") + "."
        }
    }
}
