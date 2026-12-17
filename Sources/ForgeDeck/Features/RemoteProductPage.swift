import ForgeDeckKit
import SwiftUI

// The paired Mac in this Mac's window: a sidebar section above Products with the host's products, and a page per
// product with its running plan, the agent's last lines, every plan's tasks, the backlog, and the actions it allows.
// Every button is a call over SSH that the host checks against the access it gave this Mac.

/// The host and its products, above this Mac's own. Collapsible; reads the host every minute while the app is open.
struct RemoteSidebarSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("remote.sidebar.collapsed") private var collapsed = false

    var body: some View {
        let host = model.remoteHost?.hostName ?? "Remote Mac"
        let products = model.remoteSnapshot?.products ?? []
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Motion.select) { collapsed.toggle() } } label: {
                HStack(spacing: Space.xs) {
                    Icon(collapsed ? .chevronRight : .chevronDown, size: 8, weight: .semibold).foregroundStyle(Ink.text3).frame(width: Space.md)
                    Icon(.laptop, size: 11).foregroundStyle(Ink.text3)
                    Text(host).kitType(.metaStrong, Ink.text3).lineLimit(1)
                    Spacer(minLength: 0)
                    if model.remoteBusy { ProgressView().controlSize(.mini) }
                    else if model.remoteProblem != nil { Icon(.wifiOff, size: 10).foregroundStyle(Ink.warn).help(model.remoteProblem ?? "") }
                    else { Text("\(products.count)").kitType(.meta, Ink.text3).monospacedDigit() }
                }
                .padding(.horizontal, Space.sm)
            }
            .buttonStyle(RowButtonStyle(height: 24))
            .contextMenu {
                Button("Refresh") { Task { await model.refreshRemote() } }
                SettingsLink { Text("Remote Mac Settings…") }
            }
            .accessibilityLabel("\(host), \(products.count) products, \(collapsed ? "collapsed" : "expanded")")
            if let transfer = model.outgoingTransfer {
                HStack(spacing: Space.xs) {
                    ProgressView().controlSize(.mini)
                    Text("\(transfer.productName): \(transfer.step)").kitType(.meta, Ink.text2).lineLimit(2)
                }
                .padding(.leading, Space.xl).padding(.trailing, Space.sm).padding(.vertical, Space.xs)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Transferring \(transfer.productName) to \(host): \(transfer.step)")
            }
            if !collapsed {
                if products.isEmpty {
                    Text(model.remoteProblem ?? (model.remoteBusy ? "Reading \(host)…" : "No products shared yet"))
                        .kitType(.meta, model.remoteProblem == nil ? Ink.text3 : Ink.warn).lineLimit(2)
                        .padding(.leading, Space.xl).padding(.trailing, Space.sm).padding(.vertical, Space.xs)
                }
                ForEach(products) { product in row(product) }
            }
        }
        .task(id: model.remoteHost?.deviceID) {
            // The host's state stays current while the app is open: once a minute, and at once on launch.
            while !Task.isCancelled, model.remoteHost != nil {
                if case .remote = model.route {} else { await model.refreshRemote() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func row(_ product: RemoteProduct) -> some View {
        let selected = model.route == .remote(product.slug)
        let active = product.activePlan
        return Button { model.openRemote(product.slug) } label: {
            HStack(spacing: Space.sm) {
                RemoteMonogram(name: product.name, size: 16)
                Text(product.name).kitType(selected ? .bodyMedium : .body).lineLimit(1)
                Spacer(minLength: 0)
                if let waiting = product.waiting, !waiting.isEmpty {
                    Icon(.yourTurn, size: 10, weight: .semibold).foregroundStyle(Ink.warn).help("Waiting on you: " + waiting.joined(separator: ", "))
                }
                if let comparison = model.remoteComparisons[product.slug], let icon = NewestMarker.icon(comparison) {
                    let host = model.remoteHost?.hostName ?? "the remote Mac"
                    Icon(icon, size: 10, weight: .semibold).foregroundStyle(Ink.tone(comparison.tone))
                        .help(([comparison.headline(host: host)] + [comparison.uncommitted(host: host)].compactMap { $0 }).joined(separator: ". "))
                }
                if let active {
                    let progress = active.progress
                    Text("\(progress.done)/\(progress.total)").kitType(.meta, active.running == true ? Ink.accentText : Ink.text3).monospacedDigit()
                        .help("\(active.name): \(progress.done) of \(progress.total) tasks done")
                }
                Dot(color: Ink.tone(product.tone ?? .muted))
            }
            .padding(.leading, Space.xl).padding(.trailing, Space.sm)
        }
        .buttonStyle(RowButtonStyle(selected: selected))
        .contextMenu { RemoteProductMenu(product: product) }
        .help(product.git.map { "On \(model.remoteHost?.hostName ?? "the remote Mac"): \($0.head), \($0.state)" } ?? product.name)
        .accessibilityLabel("\(product.name) on \(model.remoteHost?.hostName ?? "the remote Mac"), \(product.status ?? "")"
                            + (product.git.map { ", \($0.head), \($0.state)" } ?? "")
                            + (model.remoteComparisons[product.slug].map { ", " + $0.headline(host: model.remoteHost?.hostName ?? "the remote Mac") } ?? "")
                            + (active.map { ", plan \($0.progress.done) of \($0.progress.total) done" } ?? ""))
    }
}

/// A product's initials, for a product on the other Mac, whose icon isn't here.
struct RemoteMonogram: View {
    let name: String
    var size: CGFloat = 16

    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        Text(letters.isEmpty ? "?" : letters)
            .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(Ink.text2)
            .frame(width: size, height: size)
            .background(Ink.chip, in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

/// The sidebar's sign for which Mac has the newer commits. None when both are on the same commit with nothing uncommitted.
enum NewestMarker {
    static func icon(_ comparison: MachineComparison) -> KitIcon? {
        switch comparison.newest {
        case .there: .download
        case .here: .upload
        case .both: .diverged
        case .same: comparison.uncommitted(host: "") == nil ? nil : .info
        case .unknown: comparison.position == .unrelated ? .alert : nil
        }
    }
}

/// The right-click menu of a product on the paired Mac, on its sidebar row and its page header.
struct RemoteProductMenu: View {
    @Environment(AppModel.self) private var model
    let product: RemoteProduct

    var body: some View {
        Button("Open") { model.openRemote(product.slug) }
        Divider()
        if let git = product.git {
            if let sha = git.sha { Button("Copy Commit ID (\(git.shortSHA ?? ""))") { model.copy(sha, message: "Copied the commit ID") } }
            if let branch = git.branch { Button("Copy Branch Name") { model.copy(branch, message: "Copied the branch name") } }
        } else {
            Text("Commit not shared: update ForgeDeck on \(model.remoteHost?.hostName ?? "the remote Mac")")
        }
        Divider()
        if let local = model.localCounterpart(product) {
            Button("Open \(local.name) on This Mac") { model.open(local) }
            Button("Fetch on This Mac") { model.fetchForRemote(product) }
        }
        Button("Read Again") { Task { await model.refreshRemote() } }.disabled(model.remoteBusy)
        SettingsLink { Text("Remote Mac Settings…") }
    }
}

/// One product on the paired Mac.
struct RemoteProductPage: View {
    @Environment(AppModel.self) private var model
    let slug: String
    @State private var newIssue = ""
    @State private var answer = ""
    @State private var addingTo: UUID?
    @State private var stepTitle = ""
    @State private var stepDetail = ""
    @State private var editing: String?
    @State private var showHistory = false
    @State private var prompt = ""
    @State private var promptMode: RemotePromptMode = .plan
    @State private var afterPlan: RemotePlanStart = .unattended
    @State private var promptTerminal: String?
    @State private var openTerminals: Set<String> = []

    private var host: String { model.remoteHost?.hostName ?? "the remote Mac" }
    private var access: RemoteAccess { model.remoteAccess }

    var body: some View {
        Group {
            if let product = model.remoteProduct(slug) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xxl) {
                        header(product)
                        if access < .run { accessNote }
                        if let plan = product.activePlan { nowCard(plan, product) }
                        if access >= .run { promptCard(product) }
                        if let terminals = product.terminals { terminalsCard(terminals, product) }
                        plansCard(product)
                        backlogCard(product)
                        if let actions = product.actions, !actions.isEmpty { actionsCard(actions, product) }
                    }
                    .padding(.horizontal, Metric.pagePadding).padding(.vertical, Space.xl)
                }
            } else if let problem = model.remoteProblem {
                ErrorState(title: "Can't reach \(host)", detail: problem) { Task { await model.refreshRemote() } }
            } else {
                LoadingState(label: "Reading \(host)…")
            }
        }
        .task(id: slug) {
            // Close to live while the page is open: what the agent prints and each task's status.
            while !Task.isCancelled {
                await model.refreshRemote()
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    // MARK: Header

    private func header(_ product: RemoteProduct) -> some View {
        HStack(spacing: Space.md) {
            RemoteMonogram(name: product.name, size: 40)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.sm) {
                    Text(product.name).kitType(.productTitle).lineLimit(1).accessibilityAddTraits(.isHeader)
                    if let status = product.status { StatusPill(status, tone: product.tone ?? .muted) }
                    TagBadge("On \(host)")
                }
                if let git = product.git { gitLine(git) }
                if let comparison = model.remoteComparisons[product.slug] { compareLine(comparison) }
                Text(readLine).kitType(.meta, Ink.text3)
            }
            Spacer(minLength: Space.sm)
            IconButton(.sync, label: "Read \(host) again") { Task { await model.refreshRemote() } }
                .help("Read \(host) again. This page also reads it every few seconds.")
                .disabled(model.remoteBusy)
        }
        .contextMenu { RemoteProductMenu(product: product) }
    }

    /// Branch, commit, and state of the host's checkout. Right-click to copy.
    private func gitLine(_ git: RemoteGit) -> some View {
        HStack(spacing: Space.xs) {
            Icon(.branch, size: 11).foregroundStyle(Ink.text3)
            Text("\(host): \(git.head)").kitType(.monoSmall, Ink.text2).lineLimit(1).textSelection(.enabled)
            Text("· \(git.state)").kitType(.meta, git.conflicted ?? 0 > 0 ? Ink.warn : Ink.text3).lineLimit(1)
            if let subject = git.subject {
                Text("· \(subject)").kitType(.meta, Ink.text3).lineLimit(1).truncationMode(.tail)
            }
        }
        .help(git.committedAt.map { "Last commit \(RelativeTime.short($0, now: model.now)) on \(host)" } ?? "The checkout on \(host)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On \(host): \(git.head), \(git.state)" + (git.subject.map { ", last commit: \($0)" } ?? ""))
    }

    /// This Mac's checkout of the same project, and which Mac has the newer commits.
    private func compareLine(_ comparison: MachineComparison) -> some View {
        let notes = [comparison.uncommitted(host: host), comparison.branches(host: host),
                     comparison.counterpart.byName ? "Matched by name: \(host) doesn't share its repository yet" : nil].compactMap { $0 }
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                Icon(.laptop, size: 11).foregroundStyle(Ink.text3)
                Text("This Mac: " + [comparison.hereBranch ?? "detached", comparison.hereHead].compactMap { $0 }.joined(separator: " · "))
                    .kitType(.monoSmall, Ink.text2).lineLimit(1)
                StatusPill(comparison.headline(host: host), tone: comparison.tone)
            }
            if !notes.isEmpty {
                Text(notes.joined(separator: " · ")).kitType(.meta, comparison.hereUncommitted > 0 && comparison.thereUncommitted > 0 ? Ink.warn : Ink.text3)
                    .lineLimit(2)
            }
        }
        .help("Compared with \(comparison.counterpart.productName) on this Mac (\(comparison.counterpart.checkout.name)) by this Mac's Git"
              + (comparison.fetched ? ", after fetching" : ""))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("This Mac: \(comparison.hereBranch ?? "detached"), \(comparison.headline(host: host))" + (notes.isEmpty ? "" : ", " + notes.joined(separator: ", ")))
    }

    private var readLine: String {
        let read = model.remoteCheckedAt.map { at in
            model.now.timeIntervalSince(at) < 60 ? "Read just now" : "Read \(RelativeTime.short(at, now: model.now))"
        } ?? "Not read yet"
        return "\(read) · this Mac may \(access.title.lowercased()) there"
    }

    private var accessNote: some View {
        HStack(spacing: Space.sm) {
            Icon(.shield, size: 12).foregroundStyle(Ink.text3)
            Text("\(host) lets this Mac \(access.title.lowercased()). To start and pause plans from here, set this Mac to \(RemoteAccess.run.title) on \(host), in Settings › Remote Mac.")
                .kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.chip, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
    }

    // MARK: Now

    private func nowCard(_ plan: RemotePlan, _ product: RemoteProduct) -> some View {
        let progress = plan.progress
        let current = plan.steps.first { !$0.done }
        return SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Now", subtitle: plan.name) {
                    Text("\(progress.done) of \(progress.total) done").kitType(.meta, Ink.text3)
                }
                Text(plan.now ?? "Approved, not started").kitType(.label, Ink.tone(plan.nowTone ?? .muted)).fixedSize(horizontal: false, vertical: true)
                ProgressBar(fraction: Double(progress.done) / Double(max(progress.total, 1)))
                if let tail = plan.tail, !tail.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(tail.enumerated()), id: \.offset) { _, line in
                            Text(line).kitType(.monoSmall, Ink.text2).lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .padding(Space.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.chip, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
                    .accessibilityLabel("The agent's last lines")
                }
                if plan.waitingOnYou == true, access >= .run { answerRow(product) }
                if access >= .run {
                    HStack(spacing: Space.sm) {
                        if plan.running == true {
                            actionButton("Pause", .pause, "plan.pause", product, plan)
                            actionButton("Restart", .sync, "plan.restart", product, plan)
                            if let current {
                                actionButton("Mark Task Done", .check, "plan.mark_done", product, plan, extra: ["step": .string(current.id)])
                            }
                        } else {
                            actionButton("Start Next Task", .play, "plan.start_task", product, plan, primary: true)
                        }
                        Spacer(minLength: 0)
                        Toggle("Continue automatically", isOn: Binding(
                            get: { plan.autoContinue == true },
                            set: { on in Task { await model.remoteAct("plan.set_auto_continue", ["product": .string(product.slug), "plan": .string(plan.id.uuidString), "autoContinue": .bool(on)], key: "auto-\(plan.id)") } }))
                            .toggleStyle(.switch).controlSize(.small)
                            .help("When a task finishes, \(host) starts the next one in a fresh session.")
                    }
                }
            }
        }
    }

    private func answerRow(_ product: RemoteProduct) -> some View {
        HStack(spacing: Space.sm) {
            Icon(.yourTurn, size: 12).foregroundStyle(Ink.warn)
            KitField(placeholder: "Answer the agent: a choice number or words", text: $answer)
                .onSubmit { sendAnswer(product) }
            Button("Send") { sendAnswer(product) }.buttonStyle(.kit(.secondary, compact: true)).disabled(answer.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Esc") {
                Task { await model.remoteAct("terminal.reply", ["product": .string(product.slug), "escape": .bool(true)], key: "esc-\(product.slug)") }
            }
            .buttonStyle(.kit(.ghost, compact: true)).help("Press Escape in the agent's terminal on \(host)")
        }
    }

    private func sendAnswer(_ product: RemoteProduct) {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        answer = ""
        Task { await model.remoteAct("terminal.reply", ["product": .string(product.slug), "answer": .string(text)], key: "answer-\(product.slug)") }
    }

    private func actionButton(_ title: String, _ icon: KitIcon, _ method: String, _ product: RemoteProduct, _ plan: RemotePlan,
                              extra: [String: JSONValue] = [:], primary: Bool = false) -> some View {
        let key = "\(method)-\(plan.id)"
        var params: [String: JSONValue] = ["product": .string(product.slug), "plan": .string(plan.id.uuidString)]
        params.merge(extra) { $1 }
        return Button { Task { await model.remoteAct(method, params, key: key) } } label: {
            HStack(spacing: Space.xs) {
                if model.remoteActing.contains(key) { ProgressView().controlSize(.mini) } else { Icon(icon, size: 11) }
                Text(title)
            }
        }
        .buttonStyle(.kit(primary ? .primary : .secondary, compact: true))
        .disabled(model.remoteActing.contains(key))
    }

    // MARK: Prompt

    private func promptCard(_ product: RemoteProduct) -> some View {
        let agents = (product.terminals ?? []).filter { $0.running && $0.agent != nil }
        let mode = promptMode == .running && agents.isEmpty ? .plan : promptMode
        let key = "prompt-\(product.slug)"
        let empty = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Prompt", subtitle: mode.subtitle(host)) {
                    SegmentedPill(options: RemotePromptMode.allCases.filter { $0 != .running || !agents.isEmpty }.map { ($0, $0.title) },
                                  selection: $promptMode, compact: true)
                }
                TextEditor(text: $prompt).font(KitType.body.font).scrollContentBackground(.hidden).padding(Space.xs)
                    .frame(height: 88).background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
                    .overlay(alignment: .topLeading) {
                        if prompt.isEmpty {
                            Text(mode.placeholder).kitType(.body, Ink.text3).padding(.horizontal, Space.sm).padding(.vertical, Space.sm)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(mode.subtitle(host))
                HStack(spacing: Space.sm) {
                    switch mode {
                    case .plan:
                        Text("When it's written").kitType(.meta, Ink.text3)
                        SegmentedPill(options: RemotePlanStart.allCases.map { ($0, $0.title) }, selection: $afterPlan, compact: true)
                            .help(afterPlan.help)
                    case .running:
                        if agents.count > 1 {
                            Picker("Agent", selection: Binding(get: { promptTerminal ?? agents.first?.id ?? "" }, set: { promptTerminal = $0 })) {
                                ForEach(agents) { terminal in Text(terminal.title).tag(terminal.id) }
                            }
                            .labelsHidden().fixedSize()
                        } else if let only = agents.first {
                            Text("Into \u{201C}\(only.title)\u{201D}").kitType(.meta, Ink.text3).lineLimit(1)
                        }
                    case .agent:
                        Text("Starts \(host)'s default agent for this product in a new terminal").kitType(.meta, Ink.text3).lineLimit(1)
                    }
                    Spacer(minLength: Space.sm)
                    Button { sendPrompt(product, mode: mode, agents: agents) } label: {
                        HStack(spacing: Space.xs) {
                            if model.remoteActing.contains(key) { ProgressView().controlSize(.mini) } else { Icon(mode == .plan ? .checklist : .play, size: 11) }
                            Text(mode.verb(afterPlan))
                        }
                    }
                    .buttonStyle(.kit(.secondary, compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(empty || model.remoteActing.contains(key))
                    .help("Send to \(host) (⌘↩)")
                }
            }
        }
    }

    private func sendPrompt(_ product: RemoteProduct, mode: RemotePromptMode, agents: [RemoteTerminal]) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var params: [String: JSONValue] = ["product": .string(product.slug)]
        let method: String
        switch mode {
        case .plan:
            method = "remote.plan.new"
            params["goal"] = .string(text)
            if afterPlan != .review { params["start"] = .bool(true) }
            if afterPlan == .unattended { params["autoContinue"] = .bool(true) }
        case .agent:
            method = "remote.prompt"
            params["prompt"] = .string(text)
        case .running:
            method = "remote.agent.send"
            params["text"] = .string(text)
            if let id = promptTerminal ?? agents.first?.id, agents.contains(where: { $0.id == id }) { params["terminal"] = .string(id) }
        }
        Task {
            if await model.remoteAct(method, params, key: "prompt-\(product.slug)") { prompt = "" }
        }
    }

    // MARK: Terminals

    private func terminalsCard(_ terminals: [RemoteTerminal], _ product: RemoteProduct) -> some View {
        let running = terminals.filter(\.running).count
        return SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Terminals", subtitle: terminals.isEmpty ? "None open on \(host)" : "\(running) running on \(host)") { EmptyView() }
                if terminals.isEmpty { Text("Start one with a prompt above, or start a plan.").kitType(.meta, Ink.text3) }
                ForEach(terminals) { terminal in terminalRow(terminal, product) }
            }
        }
    }

    private func terminalRow(_ terminal: RemoteTerminal, _ product: RemoteProduct) -> some View {
        // Open by default: a running agent outside a plan task (a task's lines are already in Now).
        let open = openTerminals.contains(terminal.id)
            || (terminal.running && terminal.agent != nil && terminal.planID == nil && !openTerminals.contains("closed-" + terminal.id))
        let canShow = terminal.tail?.isEmpty == false
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Button {
                    withAnimation(Motion.select) {
                        if open { openTerminals.remove(terminal.id); openTerminals.insert("closed-" + terminal.id) }
                        else { openTerminals.insert(terminal.id); openTerminals.remove("closed-" + terminal.id) }
                    }
                } label: {
                    HStack(spacing: Space.sm) {
                        Icon(canShow ? (open ? .chevronDown : .chevronRight) : .terminal, size: canShow ? 8 : 11, weight: .semibold)
                            .foregroundStyle(Ink.text3).frame(width: Space.md)
                        Dot(color: terminal.running ? (terminal.waitingOnYou == true ? Ink.warn : Ink.ok) : Ink.text3)
                        Text(terminal.title).kitType(.labelMedium).lineLimit(1)
                    }
                }
                .buttonStyle(.plain).disabled(!canShow)
                .accessibilityLabel("\(terminal.title), \(terminal.running ? "running" : "ended")\(terminal.waitingOnYou == true ? ", waiting on you" : "")")
                TagBadge(terminal.agent.map { AgentCatalog.name($0) } ?? "Shell")
                if terminal.waitingOnYou == true { TagBadge("Waiting on you", tone: .warn) }
                Spacer(minLength: Space.sm)
                if let at = terminal.startedAt { Text(RelativeTime.short(at, now: model.now)).kitType(.meta, Ink.text3) }
                Text(terminal.id.prefix(8).lowercased()).kitType(.monoSmall, Ink.text3).help("Terminal id, for \(Brand.cliName) remote send --terminal")
                if terminal.running, terminal.agent != nil, access >= .run {
                    Button("Prompt") { promptMode = .running; promptTerminal = terminal.id }
                        .buttonStyle(.kit(.ghost, compact: true))
                        .help("Type into this agent from the Prompt card")
                }
            }
            if open, let tail = terminal.tail, !tail.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(tail.enumerated()), id: \.offset) { _, line in
                        Text(line).kitType(.monoSmall, Ink.text2).lineLimit(1).truncationMode(.tail)
                    }
                }
                .padding(Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Ink.chip, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
                .textSelection(.enabled)
                .accessibilityLabel("Last lines of \(terminal.title)")
            }
        }
    }

    // MARK: Plans

    private func plansCard(_ product: RemoteProduct) -> some View {
        let open = product.plans.filter { $0.phase != "done" }
        let done = product.plans.filter { $0.phase == "done" }
        return SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Plans", subtitle: open.isEmpty ? "None open on \(host)" : "\(open.count) open") { EmptyView() }
                ForEach(open) { plan in planBlock(plan, product) }
                if !done.isEmpty {
                    Button { withAnimation(Motion.select) { showHistory.toggle() } } label: {
                        HStack(spacing: Space.xs) {
                            Icon(showHistory ? .chevronDown : .chevronRight, size: 8, weight: .semibold)
                            Text("History · \(done.count) finished").kitType(.label, Ink.text2)
                        }
                    }
                    .buttonStyle(.plain)
                    if showHistory {
                        ForEach(done) { plan in
                            HStack(spacing: Space.sm) {
                                Icon(.check, size: 10, weight: .bold).foregroundStyle(Ink.ok)
                                Text(plan.name).kitType(.label).lineLimit(1)
                                Spacer(minLength: 0)
                                if let at = plan.finishedAt { Text(RelativeTime.short(at, now: model.now)).kitType(.meta, Ink.text3) }
                                Text("\(plan.steps.count) tasks").kitType(.meta, Ink.text3)
                            }
                        }
                    }
                }
            }
        }
    }

    private func planBlock(_ plan: RemotePlan, _ product: RemoteProduct) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Icon(.checklist, size: 12).foregroundStyle(Ink.text3)
                Text(plan.name).kitType(.labelMedium).lineLimit(1)
                TagBadge(phaseTitle(plan), tone: plan.phase == "executing" ? .accent : plan.phase == "ready" ? .warn : .muted)
                if plan.startWhenReady == true {
                    TagBadge(plan.autoContinue == true ? "Runs unattended when written" : "Starts when written", tone: .accent)
                }
                Spacer(minLength: Space.sm)
                if plan.phase == "ready", access >= .run {
                    actionButton("Approve and Run", .play, "plan.start", product, plan)
                        .help("Approves the plan on \(host) as it is and starts its first task. Review it there to leave tasks out or answer its questions.")
                }
                if access >= .addWork, plan.phase != "planning" {
                    Button("Add Step") { addingTo = plan.id; stepTitle = ""; stepDetail = "" }.buttonStyle(.kit(.ghost, compact: true))
                }
            }
            if let summary = plan.summary { Text(summary).kitType(.meta, Ink.text2).lineLimit(3) }
            ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in stepRow(step, number: index + 1, plan: plan, product: product) }
            if addingTo == plan.id { stepEditor(plan, product, step: nil) }
        }
        .padding(.vertical, Space.xs)
    }

    private func phaseTitle(_ plan: RemotePlan) -> String {
        switch plan.phase {
        case "executing": plan.running == true ? "Running" : "Approved"
        case "ready": "Ready to review"
        case "planning": "Planning"
        default: plan.phase.capitalized
        }
    }

    private func stepRow(_ step: RemotePlan.Step, number: Int, plan: RemotePlan, product: RemoteProduct) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Group {
                    if step.done { Icon(.check, size: 10, weight: .bold).foregroundStyle(Ink.ok) }
                    else { Circle().strokeBorder(Ink.tone(step.tone ?? .muted), lineWidth: 1).frame(width: 8, height: 8) } // grid: ok pending dot
                }
                .frame(width: 12)
                Text("\(number)").kitType(.monoSmall, Ink.text3).help("Task \(step.id)")
                Text(step.title).kitType(.label, step.done ? Ink.text3 : Ink.text).lineLimit(2)
                Spacer(minLength: Space.sm)
                Text(step.status ?? (step.done ? "Done" : "Not started")).kitType(.meta, Ink.tone(step.tone ?? (step.done ? .ok : .muted)))
                if !step.done, access >= .addWork, plan.phase != "planning" { stepMenu(step, plan: plan, product: product) }
            }
            if editing == step.id { stepEditor(plan, product, step: step) }
        }
        .accessibilityElement(children: .combine)
    }

    private func stepMenu(_ step: RemotePlan.Step, plan: RemotePlan, product: RemoteProduct) -> some View {
        let base: [String: JSONValue] = ["product": .string(product.slug), "plan": .string(plan.id.uuidString), "step": .string(step.id)]
        return Menu {
            Button("Edit Step…") { editing = step.id; stepTitle = step.title; stepDetail = step.detail ?? "" }
            Button("Move Up") { Task { await model.remoteAct("plan.step.move", base.merging(["offset": .int(-1)]) { $1 }, key: "move-\(step.id)") } }
            Button("Move Down") { Task { await model.remoteAct("plan.step.move", base.merging(["offset": .int(1)]) { $1 }, key: "move-\(step.id)") } }
            if access >= .run, plan.phase == "executing" {
                Button("Mark Done") { Task { await model.remoteAct("plan.mark_done", base, key: "done-\(step.id)") } }
            }
            Divider()
            Button("Remove Step") { Task { await model.remoteAct("plan.step.remove", base, key: "remove-\(step.id)") } }
        } label: { Icon(.more, size: 12).foregroundStyle(Ink.text3) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Edit, move, or remove this step on \(host)")
            .accessibilityLabel("More for task \(step.title)")
    }

    private func stepEditor(_ plan: RemotePlan, _ product: RemoteProduct, step: RemotePlan.Step?) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            KitField(placeholder: "What the task does", text: $stepTitle)
            KitField(placeholder: "Detail and how to check it (optional)", text: $stepDetail)
            HStack(spacing: Space.sm) {
                Spacer()
                Button("Cancel") { addingTo = nil; editing = nil }.buttonStyle(.kit(.ghost, compact: true))
                Button(step == nil ? "Add Step" : "Save") {
                    var params: [String: JSONValue] = ["product": .string(product.slug), "plan": .string(plan.id.uuidString),
                                                       "title": .string(stepTitle), "detail": .string(stepDetail)]
                    if let step { params["step"] = .string(step.id) }
                    let method = step == nil ? "plan.step.add" : "plan.step.edit"
                    addingTo = nil; editing = nil
                    Task { await model.remoteAct(method, params, key: "\(method)-\(plan.id)") }
                }
                .buttonStyle(.kit(.secondary, compact: true))
                .disabled(stepTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Space.md)
        .background(Ink.chip, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
    }

    // MARK: Backlog

    private func backlogCard(_ product: RemoteProduct) -> some View {
        let issues = product.issues ?? []
        return SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Backlog", subtitle: "\(product.openIssues) open on \(host)") { EmptyView() }
                if access >= .addWork {
                    HStack(spacing: Space.sm) {
                        KitField(placeholder: "Add an issue. A short note is enough.", text: $newIssue, icon: .plus).onSubmit { addIssue(product) }
                        Button("Add") { addIssue(product) }.buttonStyle(.kit(.secondary, compact: true))
                            .disabled(newIssue.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if issues.isEmpty { Text("Nothing open.").kitType(.meta, Ink.text3) }
                ForEach(issues) { issue in
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.title).kitType(.label).lineLimit(2)
                            if let detail = issue.detail { Text(detail).kitType(.meta, Ink.text3).lineLimit(2) }
                        }
                        Spacer(minLength: Space.sm)
                        if let at = issue.addedAt { Text(RelativeTime.short(at, now: model.now)).kitType(.meta, Ink.text3) }
                        if access >= .run {
                            Button("Plan") {
                                Task { await model.remoteAct("issue.plan", ["product": .string(product.slug), "ids": .array([.string(issue.id)])], key: "plan-\(issue.id)") }
                            }
                            .buttonStyle(.kit(.ghost, compact: true)).help("\(host)'s agent plans this issue; review the plan here when it's ready")
                            Button("Done") {
                                Task { await model.remoteAct("issue.done", ["product": .string(product.slug), "ids": .array([.string(issue.id)])], key: "done-\(issue.id)") }
                            }
                            .buttonStyle(.kit(.ghost, compact: true))
                        }
                    }
                }
            }
        }
    }

    private func addIssue(_ product: RemoteProduct) {
        let text = newIssue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newIssue = ""
        Task { await model.remoteAct("remote.issue.add", ["product": .string(product.slug), "text": .string(text)], key: "issue-\(product.slug)") }
    }

    // MARK: Actions

    private func actionsCard(_ actions: [String], _ product: RemoteProduct) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: Space.md) {
                CardHeader(title: "Actions", subtitle: "Approved local actions run on \(host)") { EmptyView() }
                FlowLayout(spacing: Space.sm) {
                    ForEach(actions, id: \.self) { label in
                        let key = "action-\(product.slug)-\(label)"
                        Button {
                            Task { await model.remoteAct("action.run", ["product": .string(product.slug), "label": .string(label)], key: key) }
                        } label: {
                            HStack(spacing: Space.xs) {
                                if model.remoteActing.contains(key) { ProgressView().controlSize(.mini) } else { Icon(.play, size: 10) }
                                Text(label)
                            }
                        }
                        .buttonStyle(.kit(.secondary, compact: true))
                        .disabled(access < .run || model.remoteActing.contains(key))
                    }
                }
                if access < .run { Text("Running actions needs \(RemoteAccess.run.title) on \(host).").kitType(.meta, Ink.text3) }
            }
        }
    }
}

/// What the Prompt card on a remote product does with the text.
enum RemotePromptMode: CaseIterable, Hashable {
    case plan, agent, running

    var title: String {
        switch self {
        case .plan: "Make a Plan"
        case .agent: "New Agent"
        case .running: "Running Agent"
        }
    }

    func subtitle(_ host: String) -> String {
        switch self {
        case .plan: "An agent on \(host) reads the code and writes a plan from this"
        case .agent: "Start an agent on \(host) with this prompt"
        case .running: "Type this into an agent already running on \(host)"
        }
    }

    var placeholder: String {
        switch self {
        case .plan: "What to build or fix. The agent reads the code and writes the plan's tasks."
        case .agent: "What the agent should do"
        case .running: "What to tell the running agent"
        }
    }

    func verb(_ after: RemotePlanStart) -> String {
        switch self {
        case .plan: after == .review ? "Write Plan" : after == .start ? "Write and Start" : "Write and Run Unattended"
        case .agent: "Start Agent"
        case .running: "Send"
        }
    }
}

/// What happens to a plan from the Prompt card once its agent has written it.
enum RemotePlanStart: CaseIterable, Hashable {
    case review, start, unattended

    var title: String {
        switch self {
        case .review: "Review"
        case .start: "Start"
        case .unattended: "Unattended"
        }
    }

    var help: String {
        switch self {
        case .review: "The plan waits for you to review and approve it."
        case .start: "The plan is approved as written and its first task starts; each later task waits for you."
        case .unattended: "The plan is approved as written and runs task after task on its own."
        }
    }
}

/// A thin progress bar in the accent color.
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        Capsule().fill(Ink.chip).frame(height: Space.xs)
            .overlay(alignment: .leading) {
                GeometryReader { box in Capsule().fill(Ink.accent).frame(width: box.size.width * min(max(fraction, 0), 1)) }
            }
            .accessibilityElement()
            .accessibilityLabel("\(Int((fraction * 100).rounded())) percent done")
    }
}
