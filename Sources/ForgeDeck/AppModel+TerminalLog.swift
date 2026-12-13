import ForgeDeckKit
import Foundation

// Keeps `logs/terminals/` in step with the live terminals (see TerminalLog), so a remote session can read what an
// agent printed even when the app is slow to answer IPC or the terminal has ended.

extension AppModel {
    /// Sets what an agent may do without asking in hands-off sessions. Recorded with the level, never a value.
    func setAgentAccess(_ access: AgentAccess, for program: String) {
        guard AgentCatalog.spec(program) != nil else { return }
        overseerSettings.agentAccess[program] = access == .ask ? nil : access.rawValue
        record("agent.access", detail: "agent=\(program) access=\(access.rawValue)")
    }

    /// The agent program running in a terminal, when one is: a plan task, a review, or an agent session.
    func agentProgram(in session: TerminalSession) -> String? {
        taskRuns[session.id]?.program ?? reviewSessions[session.id]?.reviewer ?? agentSessions[session.id]
    }

    func terminalLogMeta(_ session: TerminalSession, now: Date) -> TerminalLog.Meta {
        let owner = session.productID.flatMap { product($0) }
        let state: String = switch session.state {
        case .running: agentStates[session.id]?.state.title ?? session.activity
        case .exited(let code): code.map { "exited \($0)" } ?? "ended"
        case .failed: "failed to start"
        }
        return TerminalLog.Meta(id: session.id, title: session.title, productSlug: owner?.slug, agent: agentProgram(in: session),
                                startedAt: session.startedAt, lastOutputAt: session.lastOutputAt, updatedAt: now,
                                isRunning: session.isRunning, state: state)
    }

    /// Writes the text of every terminal that printed since the last pass, and the facts of every terminal (its state
    /// can change without output). The Forge Remote session itself is left out: it is the reader.
    func saveTerminalLogs(_ now: Date) {
        guard !Runtime.isSnapshot else { return }
        // Clean up once an hour (and at launch), never touching a live terminal's log.
        if lastTerminalLogPrune.map({ now.timeIntervalSince($0) >= 3_600 }) ?? true {
            lastTerminalLogPrune = now
            TerminalLog.prune(store.location, now: now, running: Set(terminals.sessions.map(\.id)))
        }
        // Only the buffer read happens here, on the main actor. Cleaning and writing go to one serial queue, and a
        // file is written only when its content changed: a spinner redrawing the same line marks the terminal dirty
        // every tick without changing what the log would hold.
        let location = store.location
        for session in terminals.sessions where session.id != remoteSessionID {
            session.refreshForeground()
            let meta = terminalLogMeta(session, now: now)
            let previous = session.savedLogMeta
            let factsChanged = previous.map { !TerminalLog.sameFacts($0, meta) } ?? true
            let stale = previous.map { now.timeIntervalSince($0.updatedAt) >= TerminalLog.metaRefresh } ?? true
            if session.logDirty {
                session.logDirty = false
                if factsChanged || stale { session.savedLogMeta = meta }
                let text = session.text
                let writer = session.logWriter
                Self.logQueue.async { writer.write(meta, text: text, location: location, forceMeta: factsChanged || stale) }
            } else if factsChanged || stale {
                session.savedLogMeta = meta
                Self.logQueue.async { TerminalLog.writeMeta(meta, location: location) }
            }
        }
    }

    nonisolated static let logQueue = DispatchQueue(label: "com.forgedeck.terminal-logs", qos: .utility)
}

/// Remembers what a terminal's log file holds, so an unchanged body is not cleaned into a new file. Used only on
/// `AppModel.logQueue`.
nonisolated final class TerminalLogWriter: @unchecked Sendable {
    private var lastHash: Int?

    func write(_ meta: TerminalLog.Meta, text: String, location: StoreLocation, forceMeta: Bool) {
        let body = TerminalLog.body(text)
        let hash = body.hashValue
        if hash != lastHash {
            lastHash = hash
            TerminalLog.write(meta, body: body, location: location)
        } else if forceMeta {
            TerminalLog.writeMeta(meta, location: location)
        }
    }
}

extension AppModel {
    /// Measures each terminal's processes every `MemoryGuard.interval`. Past the warning level the person hears once;
    /// past the stop level the largest process under that terminal (a runaway browser a test started, say) is stopped,
    /// so the Mac does not swap to a halt. The terminal and its shell keep running.
    func guardTerminalMemory(_ now: Date) {
        guard !Runtime.isSnapshot else { return }
        if let last = lastMemoryCheck, now.timeIntervalSince(last) < MemoryGuard.interval { return }
        lastMemoryCheck = now
        let live = Set(terminals.sessions.map(\.id))
        memoryLevels = memoryLevels.filter { live.contains($0.key) }
        for session in terminals.sessions where session.isRunning {
            guard let root = session.view.process?.shellPid, root > 0 else { continue }
            let usage = MemoryGuard.usage(tree: root)
            let total = usage.reduce(0) { $0 + $1.bytes }
            let level = MemoryGuard.level(total: total)
            let owner = session.productID.flatMap { product($0) }
            let place = "\(session.title)\(owner.map { " (\($0.name))" } ?? "")"
            if level == .stop, let victim = MemoryGuard.victim(usage, root: root) {
                ProcessInspector.end([victim.pid], grace: 0.5)
                let text = "\(victim.name) in \(place) used \(MemoryGuard.describe(victim.bytes)) of memory. \(Brand.name) stopped it so the Mac keeps running."
                show(text, isError: true)
                overseerNote(text, product: owner)
                record("terminal.memory.stop", product: owner, detail: "terminal=\(session.title) process=\(victim.name) bytes=\(victim.bytes)")
                memoryLevels[session.id] = .stop
            } else if level == .warn, (memoryLevels[session.id] ?? .ok) < .warn {
                let top = usage.first.map { ", most of it \($0.name)" } ?? ""
                let text = "\(place) is using \(MemoryGuard.describe(total)) of memory\(top). Past \(Int(MemoryGuard.stopFraction * 100))% of the Mac's memory, \(Brand.name) stops the largest process."
                show(text, isError: true)
                overseerNote(text, product: owner)
                record("terminal.memory.warn", product: owner, detail: "terminal=\(session.title) bytes=\(total)")
                memoryLevels[session.id] = .warn
            } else if level == .ok {
                memoryLevels[session.id] = nil
            }
        }
    }
}
