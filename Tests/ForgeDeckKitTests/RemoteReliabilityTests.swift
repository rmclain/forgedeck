import Darwin
import Foundation
import Testing
@testable import ForgeDeckKit

// The remote-control path end to end: IPC that survives slow clients and early hang-ups, terminal logs that can be
// read without the app, plans that name missing files, and steps added at a chosen place.

@Suite("Remote reliability: IPC, terminal logs, plan inputs, step placement")
struct RemoteReliabilityTests {
    private func location() throws -> StoreLocation {
        // Short, so the socket path fits in sun_path without the /tmp fallback.
        let dir = URL(fileURLWithPath: "/tmp/fd-rr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return StoreLocation(directory: dir)
    }

    private func connect(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = RemoteIPC.makeSockAddr(path: path)!
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(ok == 0)
        RemoteIPC.noSigPipe(fd)
        return fd
    }

    // MARK: IPC

    @Test("A client whose request arrives late still gets an answer (accepted sockets block)")
    func slowClient() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let server = IPCServer(location: loc) { request in .success("pong:\(request.method)") }
        try server.start()
        defer { server.stop() }

        let fd = connect(RemoteIPC.socketPath(for: loc))
        defer { close(fd) }
        // Before the fix, the server read at once, got EAGAIN, and answered "Invalid IPC request JSON."
        Thread.sleep(forTimeInterval: 0.3)
        var payload = try JSONCoding.encoder(pretty: false).encode(IPCRequest(method: "ping"))
        payload.append(0x0A)
        #expect(RemoteIPC.writeAll(fd: fd, data: payload))
        shutdown(fd, SHUT_WR)
        let reply = try JSONCoding.decoder().decode(IPCResponse.self, from: RemoteIPC.readLine(fd: fd, maxBytes: 1 << 20))
        #expect(reply.ok)
        #expect(reply.message == "pong:ping")
    }

    @Test("Many calls at once all get whole answers, large ones included")
    func concurrentAndLarge() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let big = String(repeating: "terminal line of output\n", count: 20_000) // ~480 KB, larger than a socket buffer
        let server = IPCServer(location: loc) { _ in .success(data: .object(["text": .string(big)])) }
        try server.start()
        defer { server.stop() }

        // Clients are separate processes in real use; here each gets its own Dispatch thread.
        final class Results: @unchecked Sendable {
            let lock = NSLock()
            var all: [Bool] = []
            func add(_ ok: Bool) { lock.withLock { all.append(ok) } }
        }
        let collected = Results()
        DispatchQueue.concurrentPerform(iterations: 40) { _ in
            var ok = false
            if case .success(let r) = RemoteIPC.send(IPCRequest(method: "terminal.tail"), location: loc) {
                ok = r.data?["text"]?.stringValue == big
            }
            collected.add(ok)
        }
        let results = collected.all
        #expect(results.count == 40)
        #expect(results.allSatisfy { $0 })
    }

    @Test("No app, and an app that hangs up, are told apart and never raise SIGPIPE")
    func failures() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        #expect(RemoteIPC.send(IPCRequest(method: "ping"), location: loc) == .failure(.notRunning))

        // A listener that accepts and closes at once, while the client is still writing a large request.
        let path = RemoteIPC.socketPath(for: loc)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = RemoteIPC.makeSockAddr(path: path)!
        _ = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        listen(listener, 4)
        defer { close(listener); unlink(path) }
        let acceptor = Thread {
            let client = accept(listener, nil, nil)
            if client >= 0 { close(client) }
        }
        acceptor.start()

        let huge = String(repeating: "x", count: 2_000_000)
        let result = RemoteIPC.send(IPCRequest(method: "terminal.send", params: ["text": .string(huge)]), location: loc, timeoutSeconds: 2)
        guard case .failure(.noResponse) = result else {
            Issue.record("expected noResponse, got \(result)")
            return
        }
        // Still alive: SIGPIPE would have ended the test process.
        #expect(RemoteIPC.Failure.noResponse("x").message.contains("did not answer"))
    }

    @Test("An old copy that stops after a new one starts leaves the new one's socket alone (an update relaunches this way)")
    func overlappingServers() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let old = IPCServer(location: loc) { _ in .success("old") }
        try old.start()
        let new = IPCServer(location: loc) { _ in .success("new") }
        try new.start()
        defer { new.stop() }

        old.stop()
        Thread.sleep(forTimeInterval: 0.3) // the old listener closes on its own queue
        #expect(try RemoteIPC.send(IPCRequest(method: "ping"), location: loc).get().message == "new")

        // Starting the same server again is the same overlap inside one app.
        try new.start()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(try RemoteIPC.send(IPCRequest(method: "ping"), location: loc).get().message == "new")
    }

    @Test("A deleted socket file is made again, and another copy's file is left alone")
    func restoresMissingSocket() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let path = RemoteIPC.socketPath(for: loc)
        let server = IPCServer(location: loc) { _ in .success("first") }
        try server.start()
        defer { server.stop() }
        #expect(try server.restoreIfMissing() == false)

        unlink(path)
        #expect(RemoteIPC.send(IPCRequest(method: "ping"), location: loc) == .failure(.notRunning))
        #expect(try server.restoreIfMissing())
        Thread.sleep(forTimeInterval: 0.3)
        #expect(try RemoteIPC.send(IPCRequest(method: "ping"), location: loc).get().message == "first")

        let other = IPCServer(location: loc) { _ in .success("second") }
        try other.start()
        #expect(try server.restoreIfMissing() == false)
        #expect(try RemoteIPC.send(IPCRequest(method: "ping"), location: loc).get().message == "second")

        // Stopping removes a server's own file, and a stopped server does not come back.
        other.stop()
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!FileManager.default.fileExists(atPath: path))
        server.stop()
        #expect(try server.restoreIfMissing() == false)
    }

    // MARK: Terminal logs

    @Test("Terminal logs are written, found by id or product, read, and pruned")
    func terminalLogs() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let id = UUID()
        let text = "\u{1b}[32mhello\u{1b}[0m   \nsecond line\n\n\n"
        let meta = TerminalLog.Meta(id: id, title: "Task: Baseline", productSlug: "ventureforge", agent: "agy", startedAt: now.addingTimeInterval(-600),
                                    lastOutputAt: now.addingTimeInterval(-30), updatedAt: now, isRunning: true, state: "Blocked")
        TerminalLog.write(meta, text: text, location: loc)

        #expect(TerminalLog.list(loc).map(\.id) == [id])
        let byID = try #require(TerminalLog.find(String(id.uuidString.prefix(6)), location: loc))
        #expect(byID.title == "Task: Baseline")
        #expect(TerminalLog.find("VentureForge", location: loc)?.id == id)
        #expect(TerminalLog.find("nothing", location: loc) == nil)

        let entry = TerminalLog.read(byID, lines: 10, location: loc)
        #expect(entry.lines == ["hello", "second line"])
        #expect(TerminalLog.read(byID, lines: 1, location: loc).lines == ["second line"])

        TerminalLog.prune(loc, now: now.addingTimeInterval(TerminalLog.keepDays * 86_400 + 60))
        #expect(TerminalLog.list(loc).isEmpty)
    }

    @Test("Following a terminal shows only what it added")
    func newLines() {
        let before = ["$ build", "compiling a", "compiling b"]
        #expect(TerminalLog.newLines(previous: before, current: before) == [])
        #expect(TerminalLog.newLines(previous: before, current: before + ["done", "tests pass"]) == ["done", "tests pass"])
        // Scrolled: the start fell off the top.
        #expect(TerminalLog.newLines(previous: before, current: ["compiling b", "linking"]) == ["linking"])
        #expect(TerminalLog.newLines(previous: [], current: ["a"]) == ["a"])
        // Redrawn beyond recognition: the last screenful, not the whole buffer again.
        let redrawn = (1...50).map { "row \($0)" }
        #expect(TerminalLog.newLines(previous: ["nothing alike here"], current: redrawn, fallback: 5) == Array(redrawn.suffix(5)))
    }

    @Test("The log folder stays bounded: long lines cut, old and excess ended logs removed, live ones kept")
    func logCleanup() throws {
        let loc = try location()
        defer { try? FileManager.default.removeItem(at: loc.directory) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        #expect(TerminalLog.clean(String(repeating: "x", count: 5_000)).first?.count == TerminalLog.maxLineLength + 2)
        #expect(TerminalLog.clean((1...5_000).map(String.init).joined(separator: "\n")).count == TerminalLog.keepLines)

        func save(_ age: TimeInterval, running: Bool = false) -> UUID {
            let meta = TerminalLog.Meta(id: UUID(), title: "t", productSlug: "p", agent: nil, startedAt: now.addingTimeInterval(-age),
                                        lastOutputAt: nil, updatedAt: now.addingTimeInterval(-age), isRunning: running, state: "s")
            TerminalLog.write(meta, text: String(repeating: "line\n", count: 200), location: loc)
            return meta.id
        }
        let old = save(5 * 86_400)
        let oldButLive = save(5 * 86_400, running: true)
        let recent = (0..<6).map { save(TimeInterval($0) * 60) }
        // A half-written pair and a stray file.
        try Data("x".utf8).write(to: TerminalLog.directory(loc).appending(path: "\(UUID().uuidString).log"))
        try Data("x".utf8).write(to: TerminalLog.directory(loc).appending(path: "notes.txt"))

        TerminalLog.prune(loc, now: now, running: [oldButLive], maxFiles: 4)
        let left = Set(TerminalLog.list(loc).map(\.id))
        #expect(!left.contains(old))
        #expect(left.contains(oldButLive))
        #expect(left.count == 4)
        #expect(left.isSuperset(of: Set(recent.prefix(3))))   // the newest ended ones stay
        let files = try FileManager.default.contentsOfDirectory(atPath: TerminalLog.directory(loc).path)
        #expect(files.count == 8)                              // json + log for each of the 4, nothing else

        TerminalLog.prune(loc, now: now, running: [oldButLive], maxBytes: 0)
        #expect(TerminalLog.list(loc).map(\.id) == [oldButLive])
    }

    // MARK: Agent access

    @Test("Hands-off access becomes each agent's own flags, for that session only")
    func agentAccess() throws {
        let url = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
        let codex = AgentCatalog.command(program: url, folders: [], pointer: nil, message: "Do task 1", model: nil, workingDirectory: "/tmp", access: .auto)
        #expect(codex == ["/opt/homebrew/bin/codex", "--sandbox", "workspace-write", "--ask-for-approval", "never", "Do task 1"])
        let agy = AgentCatalog.command(program: URL(fileURLWithPath: "/x/agy"), folders: [], pointer: nil, message: "go", model: nil, workingDirectory: "/tmp", access: .full)
        #expect(agy.prefix(2) == ["/x/agy", "--dangerously-skip-permissions"])
        #expect(AgentCatalog.accessFlags("claude", .edits) == ["--permission-mode", "acceptEdits"])
        #expect(AgentCatalog.accessFlags("claude", .ask).isEmpty)
        #expect(!AgentCatalog.supportsAccess("opencode") && AgentCatalog.supportsAccess("agy"))
        let plain = AgentCatalog.command(program: url, folders: [], pointer: nil, message: "go", model: nil, workingDirectory: "/tmp")
        #expect(plain == ["/opt/homebrew/bin/codex", "go"])

        var settings = OverseerSettings()
        settings.agentAccess = ["agy": "auto", "codex": "bogus"]
        let decoded = try JSONDecoder().decode(OverseerSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.access(for: "agy") == .auto)
        #expect(decoded.access(for: "codex") == .ask)
        #expect(decoded.access(for: "claude") == .ask)
        let older = try JSONDecoder().decode(OverseerSettings.self, from: Data(#"{"onLimit": "wait"}"#.utf8))
        #expect(older.agentAccess.isEmpty)
    }

    // MARK: Plan inputs

    @Test("A plan written from a brief that was never saved is caught before it runs")
    func missingBrief() throws {
        let root = try makeTempDir("inputs")
        defer { removeTemp(root) }
        try FileManager.default.createDirectory(at: root.appending(path: "docs"), withIntermediateDirectories: true)
        try write("# audit", to: root.appending(path: "docs/AUDIT.md"))

        var plan = FeaturePlan(request: "Turn the R1 Recovery prompt (docs/R1-RECOVERY-BRIEF.md) into a plan.")
        plan.title = "R1 recovery"
        plan.phase = .ready
        plan.steps = [
            .init(id: "1", title: "Baseline", detail: "Cross-check docs/AUDIT.md against sections 8 and 10."),
            .init(id: "2", title: "Access", detail: "Create docs/ACCESS-CHECKLIST.md listing provider approvals."),
            .init(id: "3", title: "Ship", detail: "See https://example.com/docs/guide.html and bump to 1.2.3/4.5.6."),
        ]
        let missing = PlanInputs.missing(in: plan, root: root.path)
        #expect(missing == ["docs/R1-RECOVERY-BRIEF.md"])
        #expect(PlanInputs.message(missing, plan: plan.name).contains("docs/R1-RECOVERY-BRIEF.md"))

        try write("# brief", to: root.appending(path: "docs/R1-RECOVERY-BRIEF.md"))
        #expect(PlanInputs.missing(in: plan, root: root.path).isEmpty)
        // Without a checkout, relative paths cannot be checked and are not reported.
        #expect(PlanInputs.missing(in: plan, root: nil).isEmpty)
    }

    @Test("Paths are found in text, URLs and version numbers are not")
    func pathsInText() {
        #expect(PlanInputs.paths(in: "Read docs/BRIEF.md and ~/notes/plan.txt, then /tmp/x.json.") == ["docs/BRIEF.md", "~/notes/plan.txt", "/tmp/x.json"])
        #expect(PlanInputs.paths(in: "See https://site.com/a/b.html") == [])
        #expect(PlanInputs.paths(in: "Upgrade from 1.2/3.4 to 2.0") == [])
    }

    // MARK: Step placement

    private func plan() -> FeaturePlan {
        var plan = FeaturePlan(request: "x")
        plan.phase = .executing
        plan.steps = [.init(id: "1", title: "One"), .init(id: "2", title: "Two"), .init(id: "3", title: "Three")]
        return plan
    }

    @Test("A step goes after, before, or at a position; a step that is not there is an error")
    func placement() throws {
        func ids(_ r: Result<FeaturePlan, FeaturePlans.EditProblem>) -> [String] { (try? r.get())?.steps.map(\.id) ?? [] }
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New")) == ["1", "2", "3", "4"])
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New", after: "1")) == ["1", "4", "2", "3"])
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New", before: "1")) == ["4", "1", "2", "3"])
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New", position: 3)) == ["1", "2", "4", "3"])
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New", position: 99)) == ["1", "2", "3", "4"])
        #expect(ids(FeaturePlans.addStep(to: plan(), title: "New", position: 0)) == ["4", "1", "2", "3"])
        #expect(FeaturePlans.addStep(to: plan(), title: "New", after: "9") == .failure(.missing))
        #expect(FeaturePlans.addStep(to: plan(), title: "New", before: "9") == .failure(.missing))

        #expect(FeaturePlans.moveStep("3", to: 1, in: plan())?.steps.map(\.id) == ["3", "1", "2"])
        #expect(FeaturePlans.moveStep("1", to: 3, in: plan())?.steps.map(\.id) == ["2", "3", "1"])
        #expect(FeaturePlans.moveStep("9", to: 1, in: plan()) == nil)
    }

    // MARK: Status

    @Test("A stale Blocked state with fresh output says so")
    func staleState() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let since = now.addingTimeInterval(-3_600)
        let still = WorkStatus.outputLine(state: "Blocked", since: since, lastOutput: now.addingTimeInterval(-120), now: now)
        #expect(still?.contains("still printing") == true)
        let quiet = WorkStatus.outputLine(state: "Blocked", since: since, lastOutput: since, now: now)
        #expect(quiet?.hasPrefix("last output") == true)
        #expect(WorkStatus.outputLine(state: "Working", since: since, lastOutput: now, now: now)?.hasPrefix("last output") == true)
        #expect(WorkStatus.outputLine(state: "Blocked", since: since, lastOutput: nil, now: now) == nil)
    }

    @Test("on/off values for switches")
    func onOff() {
        #expect(CLI.onOff("on") == true)
        #expect(CLI.onOff("OFF") == false)
        #expect(CLI.onOff("70e320b9") == nil)
    }
}

struct TerminalLogCleanTests {
    @Test func cleaningTrimsLinesAndStripsCodesOnlyWhenPresent() {
        #expect(TerminalLog.clean("one  \t\ntwo\n\n  \n") == ["one", "two"])
        #expect(TerminalLog.clean("\u{1b}[31mred\u{1b}[0m   \n") == ["red"])
        #expect(TerminalLog.clean("  indented stays") == ["  indented stays"])
        #expect(TerminalLog.body("a  \nb\n\n") == "a\nb\n")
    }

    @Test func factsIgnoreWhenTheyWereSaved() {
        let now = Date.now
        let a = TerminalLog.Meta(id: UUID(), title: "t", productSlug: nil, agent: nil, startedAt: now, lastOutputAt: nil,
                                 updatedAt: now, isRunning: true, state: "working")
        var b = a
        b.updatedAt = now.addingTimeInterval(30)
        #expect(TerminalLog.sameFacts(a, b))
        b.state = "idle"
        #expect(!TerminalLog.sameFacts(a, b))
    }
}
