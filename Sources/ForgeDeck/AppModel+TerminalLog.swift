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
        for session in terminals.sessions where session.id != remoteSessionID {
            session.refreshForeground()
            let meta = terminalLogMeta(session, now: now)
            if session.logDirty {
                session.logDirty = false
                TerminalLog.write(meta, text: session.text, location: store.location)
            } else {
                TerminalLog.writeMeta(meta, location: store.location)
            }
        }
    }
}
