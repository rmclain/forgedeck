import ForgeDeckKit
import SwiftUI

// Agent-driven Git sync on the Git & CI page: reviews dirty/ahead/behind real Git repositories,
// skips non-repos automatically, then iterates through the selected checkouts one at a time.

struct GitSyncRun: Hashable {
    var target: GitSyncTarget
    var run: UUID
    var sessionID: UUID
    var started = Date.now
}

enum GitSyncOutcome: Hashable {
    case queued
    case syncing
    case synced(String)
    case skipped(String)
    case conflict(String)
    case blocked(String)

    var label: String {
        switch self {
        case .queued: "Queued"
        case .syncing: "Syncing…"
        case .synced: "Synced"
        case .skipped: "Skipped"
        case .conflict: "Conflict"
        case .blocked: "Needs review"
        }
    }

    var tone: Tone {
        switch self {
        case .queued: .muted
        case .syncing: .accent
        case .synced: .ok
        case .skipped: .muted
        case .conflict, .blocked: .warn
        }
    }

    var detail: String {
        switch self {
        case .queued: "Waiting in the sync queue"
        case .syncing: "Agent is committing, pulling, and pushing"
        case .synced(let s), .skipped(let s), .conflict(let s), .blocked(let s): s
        }
    }
}

extension AppModel {
    var isSyncingRepos: Bool { gitSyncCurrent != nil || !gitSyncQueue.isEmpty }

    var gitSyncCandidates: [GitSyncTarget] {
        GitSync.candidates(in: portfolio, cache: cache)
    }

    /// Runs `git fetch` across every real Git checkout so ahead/behind counts are up to date.
    func fetchAllGit() {
        guard !isFetchingAllGit else { return }
        let targets: [(Product, LocalCheckout)] = activeProducts.filter { !$0.isDemo }.flatMap { product in
            product.checkouts.compactMap { checkout -> (Product, LocalCheckout)? in
                guard let git = cache.git[checkout.id], git.available, git.isRepository else { return nil }
                return (product, checkout)
            }
        }
        guard !targets.isEmpty else { return show("No local Git repositories to fetch.") }
        isFetchingAllGit = true
        Task {
            defer { isFetchingAllGit = false }
            var fetched = 0
            for (product, checkout) in targets {
                if await engine.git.fetch(path: checkout.path)?.ok == true {
                    fetched += 1
                    apply(await engine.refreshGit(product))
                }
            }
            record("git.fetch.all", detail: "fetched=\(fetched)/\(targets.count)")
            show("Fetched \(fetched) of \(targets.count) repositor\(targets.count == 1 ? "y" : "ies").")
        }
    }

    /// Opens the Sync Review sheet, or syncs a single checkout after confirmation.
    func openGitSyncSheet() {
        let candidates = gitSyncCandidates
        guard !candidates.isEmpty else {
            return show("All Git repositories are clean and up to date.")
        }
        sheet = .gitSync
    }

    /// Starts syncing a single real Git checkout (with confirmation since it pushes to remote).
    func confirmSyncCheckout(_ checkout: LocalCheckout, in product: Product) {
        guard let target = GitSync.target(for: product, checkout: checkout, cache: cache) else {
            return show("\(checkout.name) is not a syncable Git repository (skipped).", isError: true)
        }
        sheet = .confirm(ConfirmRequest(
            title: "Sync \(checkout.name)?",
            message: "An agent will inspect uncommitted work, commit safe changes, pull --rebase from upstream, and push to origin.",
            checks: [
                .init(label: "Branch", meta: target.branch, ok: true),
                .init(label: "State", meta: target.summary, ok: true),
                .init(label: "Safety", meta: "Never commits secrets or force-pushes; aborts on conflict", ok: true),
            ],
            footnote: target.stashes > 0 ? "Stashes are left untouched." : "Recorded in the audit log.",
            isProduction: false,
            confirmLabel: "Hold to Sync",
            requiresHold: true,
            icon: .branch,
            action: { [weak self] in self?.startGitSync([target]) }
        ))
    }

    /// Begins sequential agent sync for `targets`. Non-Git folders are always skipped.
    func startGitSync(_ targets: [GitSyncTarget]) {
        guard !targets.isEmpty else { return }
        stopGitSync(announce: false)
        gitSyncResults = [:]
        for target in targets { gitSyncResults[target.checkoutID] = .queued }
        gitSyncQueue = targets
        record("git.sync.start", detail: "count=\(targets.count)")
        show("Syncing \(targets.count) repositor\(targets.count == 1 ? "y" : "ies") one at a time…")
        advanceGitSync()
    }

    /// Stops the sync queue. Any repo already synced stays synced.
    func stopGitSync(announce: Bool = true) {
        gitSyncWatchTask?.cancel()
        gitSyncWatchTask = nil
        if let current = gitSyncCurrent {
            if let session = terminals.sessions.first(where: { $0.id == current.sessionID }) {
                terminals.close(session)
            }
            GitSync.removeReport(checkoutPath: current.target.checkoutPath)
            gitSyncResults[current.target.checkoutID] = .skipped("Stopped before finishing")
            gitSyncCurrent = nil
        }
        for remaining in gitSyncQueue {
            gitSyncResults[remaining.checkoutID] = .skipped("Stopped before starting")
        }
        gitSyncQueue = []
        if announce {
            record("git.sync.stop")
            show("Stopped repository sync.")
        }
    }

    private func advanceGitSync() {
        guard gitSyncCurrent == nil else { return }
        guard !gitSyncQueue.isEmpty else {
            let synced = gitSyncResults.values.filter { if case .synced = $0 { return true }; return false }.count
            let issues = gitSyncResults.values.filter {
                switch $0 { case .conflict, .blocked: true; default: false }
            }.count
            record("git.sync.finish", detail: "synced=\(synced) issues=\(issues)")
            show(issues == 0
                 ? "Finished syncing: \(synced) repositor\(synced == 1 ? "y" : "ies") synced."
                 : "Sync finished: \(synced) synced, \(issues) need\(issues == 1 ? "s" : "") attention.")
            return
        }
        let target = gitSyncQueue.removeFirst()
        guard let product = product(target.productID),
              let checkout = product.checkout(id: target.checkoutID),
              !product.isDemo, !product.isArchived else {
            gitSyncResults[target.checkoutID] = .skipped("Product or checkout unavailable")
            advanceGitSync()
            return
        }
        // Double-check it is actually a Git repository before launching an agent.
        guard let git = cache.git[checkout.id], git.available, git.isRepository else {
            gitSyncResults[target.checkoutID] = .skipped("Not a Git repository")
            advanceGitSync()
            return
        }

        gitSyncResults[target.checkoutID] = .syncing
        let runID = UUID()
        GitSync.removeReport(checkoutPath: checkout.path)

        Task {
            // Fetch before starting the agent so upstream state is fresh.
            _ = await engine.git.fetch(path: checkout.path)
            guard gitSyncResults[target.checkoutID] == .syncing else { return }

            let prompt = GitSync.prompt(for: target, run: runID)
            guard let session = startSetupAgent(product, checkout: checkout, prompt: prompt, title: "Sync: \(checkout.name)", audit: "git.sync.repo") else {
                gitSyncResults[target.checkoutID] = .blocked("Could not start agent terminal")
                advanceGitSync()
                return
            }
            let active = GitSyncRun(target: target, run: runID, sessionID: session.id)
            gitSyncCurrent = active
            watchGitSync(active, product: product, session: session)
        }
    }

    private func watchGitSync(_ active: GitSyncRun, product: Product, session: TerminalSession) {
        gitSyncWatchTask?.cancel()
        gitSyncWatchTask = Task { [weak self] in
            let deadline = Date.now.addingTimeInterval(15 * 60)
            var report: GitSync.Report?
            while !Task.isCancelled, Date.now < deadline {
                try? await Task.sleep(for: .milliseconds(500))
                if let found = await Task.detached(operation: { GitSync.readReport(checkoutPath: active.target.checkoutPath, run: active.run) }).value {
                    report = found
                    break
                }
                if !session.isRunning {
                    // Check one last time right after exit.
                    report = await Task.detached(operation: { GitSync.readReport(checkoutPath: active.target.checkoutPath, run: active.run) }).value
                    break
                }
            }
            guard !Task.isCancelled, let self, self.gitSyncCurrent?.run == active.run else { return }
            GitSync.removeReport(checkoutPath: active.target.checkoutPath)

            let outcome: GitSyncOutcome
            if let report {
                let warnSuffix = (report.warnings ?? []).isEmpty ? "" : " (Warnings: \((report.warnings ?? []).joined(separator: "; ")))"
                let text = report.summary + warnSuffix
                switch report.status {
                case .synced: outcome = .synced(text)
                case .skipped: outcome = .skipped(text)
                case .conflict: outcome = .conflict(text)
                case .blocked: outcome = .blocked(text)
                }
                // Close the sync terminal cleanly once the agent reported done, unless there's a conflict/blocker to inspect.
                if report.status == .synced || report.status == .skipped {
                    if let live = self.terminals.sessions.first(where: { $0.id == active.sessionID }) {
                        self.terminals.close(live)
                    }
                }
            } else if Date.now >= deadline {
                outcome = .blocked("Timed out after 15 minutes without writing a sync report")
            } else {
                outcome = .blocked("Agent exited without writing a sync report")
            }

            self.gitSyncResults[active.target.checkoutID] = outcome
            self.gitSyncCurrent = nil
            self.record("git.sync.repo.done", product: product, detail: "checkout=\(active.target.checkoutName) status=\(outcome.label.lowercased())")
            self.apply(await self.engine.refreshGit(product))
            self.advanceGitSync()
        }
    }
}

/// Review sheet before batch-syncing dirty, ahead, or behind Git repositories.
struct GitSyncSheet: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Set<UUID> = []
    @State private var initialized = false
    @State private var skipFailingCI = false
    @State private var holding = false
    @State private var progress: CGFloat = 0

    var body: some View {
        let candidates = model.gitSyncCandidates
        let filtered = skipFailingCI ? candidates.filter { !$0.ciFailing } : candidates
        let chosen = filtered.filter { selected.contains($0.id) }
        let agent = AgentCatalog.name(model.portfolio.agentProgram(for: nil))

        SheetPanel(width: 580) {
            SheetHeader(icon: .sync, tone: .accent, title: "Sync Git Repositories",
                        message: "\(agent) iterates through each selected repo: commits safe changes, pulls --rebase, and pushes. Non-Git folders, secrets, and stashes are skipped.")
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.md) {
                    Text("\(chosen.count) of \(filtered.count) selected").kitType(.labelMedium, Ink.text2)
                    Spacer()
                    Toggle("Skip failing CI", isOn: $skipFailingCI)
                        .toggleStyle(.checkbox).kitType(.meta, Ink.text2)
                    Button(chosen.count == filtered.count ? "Deselect All" : "Select All") {
                        if chosen.count == filtered.count {
                            selected.removeAll()
                        } else {
                            selected = Set(filtered.map(\.id))
                        }
                    }
                    .buttonStyle(.kit(.link))
                }

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(filtered) { target in
                            HStack(spacing: Space.md) {
                                Toggle(isOn: Binding(
                                    get: { selected.contains(target.id) },
                                    set: { on in if on { selected.insert(target.id) } else { selected.remove(target.id) } }
                                )) { EmptyView() }
                                    .toggleStyle(.checkbox).labelsHidden()
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: Space.xs) {
                                        Text(target.checkoutName).kitType(.labelMedium)
                                        Text(target.branch).kitType(.monoSmall, Ink.text3)
                                        if target.ciFailing { TagBadge("CI failing", tone: .err) }
                                        if target.stashes > 0 { Chip("\(target.stashes) stashed") }
                                    }
                                    Text(target.summary).kitType(.meta, Ink.text2)
                                }
                                Spacer(minLength: Space.sm)
                                if !target.hasUpstream { TagBadge("No upstream") }
                            }
                            .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
                            .hairlineBelow()
                        }
                    }
                }
                .frame(maxHeight: 280)
                .background(Ink.panel2, in: RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metric.tileRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))

                Text("Guardrails: never commits .env/secrets, never force-pushes on main/master, aborts cleanly on rebase conflicts, and leaves stashes untouched.")
                    .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.xl)
            SheetFooter {
                Button("Fetch All First") { model.fetchAllGit() }
                    .buttonStyle(.kit(.secondary))
                    .disabled(model.isFetchingAllGit)
                Spacer()
                Button("Cancel") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
                HoldConfirmButton(
                    label: chosen.isEmpty ? "Select a Repo" : "Hold to Sync \(chosen.count) Repo\(chosen.count == 1 ? "" : "s")",
                    disabled: chosen.isEmpty
                ) {
                    model.sheet = nil
                    model.startGitSync(chosen)
                }
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            selected = Set(candidates.map(\.id))
        }
    }
}

/// Compact press-and-hold confirmation button for remote-write actions inside custom sheets.
private struct HoldConfirmButton: View {
    let label: String
    var disabled = false
    let action: () -> Void
    @State private var holdTask: Task<Void, Never>?
    @State private var fraction: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            GeometryReader { geo in
                Ink.accent.opacity(0.28).frame(width: geo.size.width * fraction)
            }
            Text(label).kitType(.labelMedium, disabled ? Ink.text3 : Ink.onAccent)
                .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        }
        .fixedSize(horizontal: true, vertical: true)
        .background(disabled ? Ink.chip : Ink.accent, in: RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Metric.rowRadius, style: .continuous))
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !disabled, holdTask == nil else { return }
                let start = Date.now
                holdTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(20))
                        guard !Task.isCancelled else { break }
                        let p = min(1, CGFloat(Date.now.timeIntervalSince(start) / 0.65))
                        fraction = p
                        if p >= 1 {
                            holdTask = nil
                            fraction = 0
                            action()
                            break
                        }
                    }
                }
            }
            .onEnded { _ in
                holdTask?.cancel()
                holdTask = nil
                fraction = 0
            })
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
        .accessibilityAction { if !disabled { action() } }
    }
}
