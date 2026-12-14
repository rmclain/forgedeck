import ForgeDeckKit
import SwiftUI

/// Overview's Agents card: every agent running in a terminal here (plan tasks, reviews, and sessions started any other
/// way), what it is doing in words, how much usage that agent has left, and the overseer's suggestion when one waits on the person. The queue and the latest overseer note sit
/// under the rows. With nothing running it is one line that leads to the ForgeMaster page.
struct AgentsCard: View {
    @Environment(AppModel.self) private var model
    /// On the ForgeMaster page the card explains itself when empty instead of shrinking to a line.
    var onPage = false

    var body: some View {
        let rows = model.agentBoard
        let settings = model.overseerSettings
        if rows.isEmpty && settings.queue.isEmpty && model.overseerLog.isEmpty && model.groupProposals.isEmpty {
            if onPage {
                EmptyState(icon: .forgemaster, title: "No agents running right now",
                           message: "Start an agent from a product, start a task from its Plans tab, or queue plans below for tonight. Every agent in \(Brand.name)'s terminal shows here, with what it is doing and what ForgeMaster did about it. Agents in another terminal app can't be watched.",
                           compact: true)
                    .frame(maxWidth: .infinity)
                    .card()
            } else {
                Button { model.go(.forgemaster) } label: {
                    HStack(spacing: Space.sm) {
                        Icon(.forgemaster, size: 12).foregroundStyle(Ink.text2)
                        Text("Agents").kitType(.section)
                        Text("No agents running. ForgeMaster watches every agent you start here.").kitType(.meta, Ink.text3)
                        Spacer()
                        Text("Open ForgeMaster").kitType(.labelMedium, Ink.accent)
                    }
                    .padding(.horizontal, Space.lg).padding(.vertical, Space.md).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .card()
                .help("Open the ForgeMaster page (⌘0)")
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.sm) {
                    Text("Agents").kitType(.section)
                    let waiting = rows.filter(\.state.needsPerson).count
                    Text(rows.isEmpty ? "None running" : "\(rows.count) agent\(rows.count == 1 ? "" : "s")" + (waiting > 0 ? " · \(waiting) waiting on you" : ""))
                        .kitType(.meta, waiting > 0 ? Ink.warn : Ink.text3)
                    Spacer()
                    if !model.groupProposals.isEmpty, !model.isGroupSheet {
                        Button("Review Suggested Groups") { model.sheet = .groupProposals }.buttonStyle(.kit(.ghost, compact: true))
                            .help("\(model.groupProposals.count) product\(model.groupProposals.count == 1 ? "" : "s") would move to another sidebar group")
                    }
                    if model.forgeMasterBusy {
                        HStack(spacing: Space.xs) {
                            ProgressView().controlSize(.mini)
                            Text("ForgeMaster is thinking").kitType(.meta, Ink.text3)
                        }
                    }
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
                ForEach(rows) { row in AgentRow(row: row).hairlineAbove() }
                if !settings.queue.isEmpty, !onPage { QueueStrip().hairlineAbove() }
                if let last = model.overseerLog.last, !onPage {
                    HStack(spacing: Space.sm) {
                        Icon(.sparkle, size: 10).foregroundStyle(Ink.text3)
                        Text(last.text).kitType(.meta, Ink.text3).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Space.sm)
                        Text(RelativeTime.short(last.at, now: model.now)).kitType(.meta, Ink.text3).fixedSize()
                    }
                    .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
                    .hairlineAbove()
                    .help(model.overseerLog.suffix(6).map(\.text).joined(separator: "\n"))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Latest from the overseer: \(last.text)")
                }
            }
            .background(Ink.panel, in: RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius, style: .continuous).strokeBorder(Ink.line, lineWidth: Metric.hairline))
        }
    }
}

struct AgentRow: View {
    @Environment(AppModel.self) private var model
    let row: AgentBoardRow

    private var others: [AgentSpec] { AgentCatalog.installed().filter { $0.program != row.program } }

    var body: some View {
        HStack(alignment: .center, spacing: Space.md) {
            if let product = row.productID.flatMap({ model.product($0) }) {
                ProjectIcon(product, size: 24)
            } else {
                Icon(.terminal, size: 12).foregroundStyle(Ink.text2).frame(width: 24, height: 24) // grid: ok matches the 24 pt product icon
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(row.productName).kitType(.bodyMedium).lineLimit(1)
                    Text(subtitle).kitType(.label, Ink.text2).lineLimit(1).truncationMode(.tail)
                    if row.isDemo { DemoBadge() }
                }
                HStack(spacing: Space.xs) {
                    Text(AgentCatalog.name(row.program)).kitType(.metaMedium, Ink.text2)
                    Text("·").kitType(.meta, Ink.text3)
                    Text(row.state.detail(now: model.now)).kitType(.meta, Ink.text3).lineLimit(1).truncationMode(.tail)
                    if let left = row.left {
                        Text("·").kitType(.meta, Ink.text3)
                        Text("\(Int(left))% left").kitType(.meta, left < model.overseerSettings.minimumLeft ? Ink.warn : Ink.text3).monospacedDigit().fixedSize()
                    }
                }
            }
            Spacer(minLength: Space.sm)
            StatusPill(row.state.title, tone: row.state.tone)
            actions
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.productName), \(subtitle), \(AgentCatalog.name(row.program)), \(row.state.title)")
    }

    private var subtitle: String {
        if row.isSession { return row.stepTitle.isEmpty ? "Agent session" : row.stepTitle }
        return row.isReview ? row.stepTitle : "Task \(row.stepID) · \(row.stepTitle)"
    }

    @ViewBuilder private var actions: some View {
        switch row.suggestion {
        case .switchTo(let choice)?:
            Button("Continue with \(AgentCatalog.name(choice.program))") { model.acceptSuggestion(row) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .help("Commit the work so far on the plan branch and continue task \(row.stepID) with \(AgentCatalog.name(choice.program)). \(choice.reason).")
        case .waitUntil(let date, _)?:
            Button("Wait for Reset") { model.acceptSuggestion(row) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .help("Start task \(row.stepID) again with \(AgentCatalog.name(row.program)) \(RelativeTime.short(date, now: model.now)), when its usage resets")
        case .ask?, nil:
            EmptyView()
        }
        if row.sessionID != nil, !row.isReview, !row.isSession, !row.isDemo, !others.isEmpty {
            AgentModelMenu(product: row.productID.flatMap { model.product($0) }, excluding: row.program,
                           detail: { program in AgentHeadroom.left(program, usage: model.usage, now: model.now).map { "\(Int($0))% left" } },
                           action: { program, chosen in model.continueTask(row, with: program, model: chosen) }) { Icon(.handoff, size: 12) }
                .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                .help("Continue task \(row.stepID) with another agent and model").accessibilityLabel("Continue task \(row.stepID) with another agent")
        }
        IconButton(.terminal, label: row.sessionID == nil ? "Open the plan" : "Show the terminal") { model.showSession(row) }
    }
}

/// The overnight queue: plans that run one after another, each with the agent that has usage left.
struct QueueStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.overseerSettings
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Icon(.queue, size: 11).foregroundStyle(Ink.text2)
                Text("Queue").kitType(.labelStrong)
                Text(state(settings)).kitType(.meta, Ink.text3)
                Spacer()
                if settings.queueActive {
                    Button("Stop") { model.stopQueue() }.buttonStyle(.kit(.ghost, compact: true))
                        .help("Start nothing new. Tasks already running go on.")
                } else {
                    Button("Start Tonight") { model.startQueue(at: OverseerQueue.next(hour: 23, after: .now)) }
                        .buttonStyle(.kit(.ghost, compact: true)).help("Start the queue at 11 PM")
                    Button("Start Now") { model.startQueue() }.buttonStyle(.kit(.secondary, compact: true))
                        .help("Run the queued plans one after another, each task with an agent that has usage left")
                }
            }
            ForEach(Array(settings.queue.enumerated()), id: \.element.planID) { index, item in
                let plan = model.plan(item.planID, in: item.productID)
                HStack(spacing: Space.sm) {
                    Text("\(index + 1)").kitType(.monoSmall, Ink.text3).frame(width: 16, alignment: .trailing)
                    Text(model.product(item.productID)?.name ?? "Missing product").kitType(.labelMedium).lineLimit(1)
                    Text(plan?.name ?? "Missing plan").kitType(.label, Ink.text2).lineLimit(1).truncationMode(.tail)
                    if let plan { Text("\(plan.progress.done)/\(plan.progress.total)").kitType(.meta, Ink.text3).monospacedDigit() }
                    if plan?.phase == .ready { TagBadge("Approves as is") }
                    Spacer(minLength: Space.sm)
                    IconButton(.chevronDown, label: "Move down") { model.moveQueued(item.planID, by: 1) }.disabled(index == settings.queue.count - 1)
                    IconButton(.xmark, label: "Remove from the queue") { model.unqueue(item.planID) }
                }
            }
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
    }

    private func state(_ settings: OverseerSettings) -> String {
        let count = "\(settings.queue.count) plan\(settings.queue.count == 1 ? "" : "s")"
        guard settings.queueActive else { return count + " · not started" }
        if let at = settings.queueStartsAt, at > model.now { return count + " · starts \(at.formatted(date: .omitted, time: .shortened))" }
        return count + " · running, \(settings.queueParallel) at a time"
    }
}

/// Sidebar groups ForgeMaster or a request suggested. Nothing moves until the person applies them.
struct GroupProposalsSheet: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<UUID> = []

    var body: some View {
        SheetPanel(width: 500) {
            SheetHeader(icon: .projects, tone: .accent, title: "Suggested Sidebar Groups",
                        message: "ForgeMaster's suggestion. Untick what you want to keep where it is. Drag products in the sidebar to change it later.")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.groupProposals) { proposal in
                    if let product = model.product(proposal.productID) {
                        Toggle(isOn: Binding(get: { chosen.contains(proposal.productID) },
                                             set: { if $0 { chosen.insert(proposal.productID) } else { chosen.remove(proposal.productID) } })) {
                            HStack(spacing: Space.sm) {
                                ProjectIcon(product, size: 18)
                                Text(product.name).kitType(.bodyMedium).lineLimit(1)
                                Spacer(minLength: Space.sm)
                                Text(proposal.from).kitType(.label, Ink.text3).lineLimit(1)
                                Icon(.chevronRight, size: 9).foregroundStyle(Ink.text3)
                                Text(proposal.to).kitType(.labelMedium).lineLimit(1)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.vertical, Space.xs)
                        .accessibilityLabel("Move \(product.name) from \(proposal.from) to \(proposal.to)")
                    }
                }
            }
            .padding(.horizontal, Space.xl)
            SheetFooter(note: "\(chosen.count) of \(model.groupProposals.count) chosen") {
                Button("Cancel") { model.groupProposals = []; model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
                Button("Move") { model.applyGroupProposals(chosen) }.buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .onAppear { chosen = Set(model.groupProposals.map(\.productID)) }
    }
}

/// Settings › Overseer.
struct OverseerSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let installed = Set(AgentCatalog.installed().map(\.program))
        let settings = model.overseerSettings
        Section {
            Picker("When a task's agent runs out of usage", selection: binding(\.onLimit)) {
                ForEach(OverseerSettings.OnLimit.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("Agents to continue with") {
                VStack(alignment: .trailing, spacing: Space.xs) {
                    ForEach(Array(settings.order.enumerated()), id: \.element) { index, program in
                        HStack(spacing: Space.sm) {
                            Text("\(index + 1). \(AgentCatalog.name(program))").foregroundStyle(installed.contains(program) ? .primary : .secondary)
                            if !installed.contains(program) { Text("not installed").font(.caption).foregroundStyle(.secondary) }
                            Button { move(program, by: -1) } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless).disabled(index == 0).accessibilityLabel("Move \(AgentCatalog.name(program)) up")
                        }
                    }
                }
            }
            Stepper("Pick an agent only with \(Int(settings.minimumLeft))% or more left", value: binding(\.minimumLeft), in: 5...80, step: 5)
            Stepper("Move one task at most \(settings.maxSwitches) time\(settings.maxSwitches == 1 ? "" : "s")", value: binding(\.maxSwitches), in: 0...5)
        } header: { Text("Usage limits") } footer: {
            Text("Applies to plans set to Continue automatically and to queued plans. For others, the Agents card on Overview suggests it and waits for you. Before another agent takes over, \(Brand.name) commits the work so far as a WIP commit on the plan's own branch (never the default branch, never pushed, never files that look private).")
        }
        Section {
            ForEach(AgentCatalog.all.filter { installed.contains($0.program) }) { spec in
                if AgentCatalog.supportsAccess(spec.program) {
                    Picker(spec.name, selection: accessBinding(spec.program)) {
                        ForEach(AgentAccess.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } else {
                    LabeledContent(spec.name) { Text("Set in its own config").foregroundStyle(.secondary) }
                }
            }
        } header: { Text("Permissions for hands-off work") } footer: {
            Text("What each agent may do without stopping to ask, when \(Brand.name) starts it: plan tasks, helpers, reviews, and setup. \(Brand.name) passes the agent's own flags for that session only; nothing is written to the agent's config, and a terminal you open yourself still asks as usual. Accept edits: file changes go ahead, commands ask. Auto in the project: edits and commands go ahead, inside the agent's sandbox where it has one (Codex: workspace-write, never ask). Full access turns every prompt and sandbox off; use it only on a Mac and repositories you trust.")
        }
        Section {
            Toggle("Run the product's check command when a task reports done", isOn: binding(\.verifyTasks))
            Toggle("Review each finished task with another agent automatically", isOn: binding(\.reviewTasks))
            Toggle("Audit each new plan automatically, without asking", isOn: binding(\.critiquePlans))
        } header: { Text("Before the plan moves on") } footer: {
            Text("The check command is the approved action chosen in a product's Settings tab, or one named test or check. A failed check sends the task back to its agent with the output. A review's important findings become a new step right after the task. A plan audit has another agent read a ready plan for UI/UX, gameplay, security, or best practices and suggest edits; you accept the ones you agree with before approving. Press Audit Plan on a plan to pick the audits and the agent. Automatic audits use UI/UX, plus Gameplay for a game.")
        }
        Section {
            Toggle("Answer a stopped task from decisions already made", isOn: binding(\.answerFromMemory))
            Toggle("Hand off questions and test checks to a helper agent during auto-continue", isOn: binding(\.autoHelper))
            Picker("Runs on", selection: binding(\.forgeMasterProgram)) {
                ForEach(ForgeMaster.programs, id: \.self) { Text(AgentCatalog.name($0) + (installed.contains($0) ? "" : " (not installed)")).tag($0) }
            }
            TextField("Model", text: binding(\.forgeMasterModel), prompt: Text("haiku"))
            Stepper("At most \(settings.dailyWakeLimit) runs a day (\(model.forgeMasterRunsToday) today)", value: binding(\.dailyWakeLimit), in: 0...200, step: 5)
            LabeledContent("Sidebar") { Button("Suggest Groups…") { model.suggestGroups() }.disabled(model.forgeMasterBusy) }
        } header: { Text("ForgeMaster") } footer: {
            Text("ForgeMaster runs on a cheap model only when something needs judgment: a task stopped with a question, or you asked for sidebar groups. It runs with no tools, in an empty folder, on the text \(Brand.name) gives it, and an answer must name the earlier decision it came from. It never deploys, pushes, or decides a purchase, a login, or a manual test.")
        }
        Section {
            Stepper("Run \(settings.queueParallel) product\(settings.queueParallel == 1 ? "" : "s") at a time", value: binding(\.queueParallel), in: 1...4)
        } header: { Text("Queue") } footer: {
            Text("Add plans to the queue from a plan's More menu. The queue starts on Overview, now or tonight, and gives each task the agent with usage left.")
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<OverseerSettings, Value>) -> Binding<Value> {
        Binding(get: { model.overseerSettings[keyPath: path] }, set: { model.overseerSettings[keyPath: path] = $0 })
    }

    private func accessBinding(_ program: String) -> Binding<AgentAccess> {
        Binding(get: { model.overseerSettings.access(for: program) },
                set: { model.setAgentAccess($0, for: program) })
    }

    private func move(_ program: String, by offset: Int) {
        var order = model.overseerSettings.order
        guard let index = order.firstIndex(of: program) else { return }
        let target = min(max(0, index + offset), order.count - 1)
        order.swapAt(index, target)
        model.overseerSettings.failoverOrder = order
    }
}


// MARK: ForgeMaster page

/// ForgeMaster's own page: the agents on plan tasks in every product, the queue, usage left per agent, what
/// ForgeMaster did lately, and how it is set to behave.
struct ForgeMasterPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let rows = model.agentBoard
        let settings = model.overseerSettings
        let waiting = rows.filter(\.state.needsPerson).count
        Page {
            PageHeader(title: "ForgeMaster", subtitle: "Watches every agent in \(Brand.name)'s terminal by reading the terminal itself, so no agent has to report in. On plans it moves a task to another agent when one runs out of usage, checks and reviews finished tasks, reviews plans when you ask, answers questions from what you already decided, and runs queued plans overnight. It never deploys, pushes, or reads a secret.") {
                Button("Overseer Settings…") { SettingsState.shared.tab = .overseer; openSettings() }
                    .buttonStyle(.kit(.secondary, compact: true))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: Space.md)], spacing: Space.md) {
                MetricTile(label: "Agents working", value: "\(rows.filter { $0.state == .working }.count)",
                           sub: rows.isEmpty ? "None running" : "\(rows.count) agent\(rows.count == 1 ? "" : "s") in all", tone: rows.isEmpty ? .muted : .ok)
                MetricTile(label: "Waiting on you", value: "\(waiting)", sub: waiting == 0 ? "Nothing needs you" : "Answer or choose below", tone: waiting == 0 ? .ok : .warn)
                MetricTile(label: "Queued plans", value: "\(settings.queue.count)",
                           sub: settings.queueActive ? (settings.queueStartsAt.map { $0 > model.now ? "Starts \($0.formatted(date: .omitted, time: .shortened))" : "Running" } ?? "Running") : "Not started",
                           tone: settings.queue.isEmpty ? .muted : .accent)
                MetricTile(label: "ForgeMaster runs today", value: "\(model.forgeMasterRunsToday)",
                           sub: "of \(settings.dailyWakeLimit) · \(AgentCatalog.name(settings.forgeMasterProgram)) \(settings.forgeMasterModel)", tone: .muted)
            }
            AgentsCard(onPage: true)
            AdaptiveColumns {
                ForgeMasterQueueCard().frame(minWidth: 420, maxWidth: .infinity)
                VStack(spacing: Space.lg) {
                    ForgeMasterUsageCard()
                    ForgeMasterRulesCard()
                }
                .frame(minWidth: 320)
            }
            PlanHistoryCard(entries: PlanHistory.entries(model.activeProducts, includingDemo: true), subtitle: "every product, newest first")
            ForgeMasterLogCard()
        }
    }
}

/// The overnight queue, with the plans that could join it.
private struct ForgeMasterQueueCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.overseerSettings
        let candidates = model.activeProducts.filter { !$0.isDemo }.flatMap { product in
            (product.plans ?? []).filter { OverseerQueue.isQueueable($0) && !model.isQueued($0.id) }.map { (product, $0) }
        }
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Queue", subtitle: settings.queue.isEmpty ? "Plans run one after another, each with the agent that has the most usage left" : "\(settings.queue.count) plan\(settings.queue.count == 1 ? "" : "s")") {
                if !settings.queue.isEmpty, !settings.queueActive {
                    Button("Start Tonight") {
                        model.startQueue(at: OverseerQueue.next(hour: 23, minute: 0, after: model.now))
                    }
                    .buttonStyle(.kit(.secondary, compact: true)).help("Start the queue at 11:00 PM")
                }
            }
            .padding(Space.lg)
            if !settings.queue.isEmpty { QueueStrip().hairlineAbove() }
            if candidates.isEmpty {
                Text(settings.queue.isEmpty ? "No plan is ready to queue. A plan can join once its steps are written: approved, or ready to approve as it is." : "Every ready plan is queued.")
                    .kitType(.label, Ink.text2).padding(.horizontal, Space.lg).padding(.vertical, Space.md).hairlineAbove()
            } else {
                Text("Ready to queue").kitType(.metaStrong, Ink.text3).padding(.horizontal, Space.lg).padding(.top, Space.md).padding(.bottom, Space.xs).hairlineAbove()
                ForEach(candidates, id: \.1.id) { product, plan in
                    HStack(spacing: Space.sm) {
                        Text(product.name).kitType(.labelStrong).lineLimit(1).fixedSize()
                        Text(plan.name).kitType(.label, Ink.text2).lineLimit(1)
                        let progress = plan.progress
                        Text("\(progress.done)/\(progress.total)").kitType(.meta, Ink.text3)
                        Spacer(minLength: Space.sm)
                        Button("Add to Queue") { model.queuePlan(plan, in: product) }.buttonStyle(.kit(.ghost, compact: true))
                    }
                    .padding(.horizontal, Space.lg).padding(.vertical, Space.xs)
                }
                Spacer().frame(height: Space.sm)
            }
        }
        .card()
    }
}

/// Usage left for each installed agent, which is what failover and the queue choose by.
private struct ForgeMasterUsageCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let order = model.overseerSettings.order
        let installed = AgentCatalog.installed().map(\.program)
        let agents = order.filter(installed.contains) + installed.filter { !order.contains($0) }
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Usage left", subtitle: "In failover order").padding(Space.lg)
            if agents.isEmpty {
                Text("No agents found on this Mac.").kitType(.label, Ink.text2).padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
            }
            ForEach(agents, id: \.self) { program in
                let left = AgentHeadroom.left(program, usage: model.usage, now: model.now)
                let reset = AgentHeadroom.nextReset(program, usage: model.usage, now: model.now)
                HStack(spacing: Space.sm) {
                    Text(AgentCatalog.name(program)).kitType(.label).lineLimit(1)
                    Spacer(minLength: Space.sm)
                    if let left {
                        if left < Double(model.overseerSettings.minimumLeft), let reset {
                            Text("resets \(RelativeTime.short(reset, now: model.now))").kitType(.meta, Ink.text3)
                        }
                        StatusPill("\(Int(left))% left", tone: left < Double(model.overseerSettings.minimumLeft) ? .warn : .ok)
                    } else {
                        Text("No limits reported").kitType(.meta, Ink.text3)
                    }
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.xs).hairlineAbove()
            }
            Spacer().frame(height: Space.sm)
        }
        .card()
    }
}

/// How ForgeMaster is set to behave, in words, with a way to change it.
private struct ForgeMasterRulesCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let settings = model.overseerSettings
        let lines: [(KitIcon, String)] = [
            (.handoff, "Out of usage: " + settings.limitAction.title.lowercased() + (settings.limitAction == .switchAgent ? " with \(Int(settings.minimumLeft))% or more left, at most \(settings.maxSwitches) times" : "")),
            (.check, settings.verifyTasks ? "Runs the check command before a task counts" : "Does not run a check command"),
            (.eye, settings.reviewTasks ? "Another agent reviews each finished task" : "Reviews a task when you press Review"),
            (.sparkle, settings.answerFromMemory ? "Answers stopped tasks from earlier decisions" : "Leaves every question to you"),
            (.sync, settings.autoHelper ? "Hands off auto-continue questions & test checks to a helper agent (up to \(AutoHelper.maxRoundsPerRun) rounds)" : "Pauses auto-continue when memory has no answer"),
            (.eye, settings.critiquePlans ? "Another agent audits each new plan" : "Audits a plan when you press Audit Plan"),
        ]
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "How it behaves") {
                Button("Change…") { SettingsState.shared.tab = .overseer; openSettings() }.buttonStyle(.kit(.link))
            }
            .padding(Space.lg)
            ForEach(lines, id: \.1) { icon, text in
                HStack(spacing: Space.sm) {
                    Icon(icon, size: 12).foregroundStyle(Ink.text2).frame(width: Space.lg)
                    Text(text).kitType(.label).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.xs)
            }
            HStack {
                Button(model.forgeMasterBusy ? "Thinking…" : "Suggest Sidebar Groups") { model.suggestGroups() }
                    .buttonStyle(.kit(.ghost, compact: true)).disabled(model.forgeMasterBusy)
                    .help("ForgeMaster suggests groups for your products. Nothing moves until you accept.")
                Spacer()
            }
            .padding(Space.md)
        }
        .card()
    }
}

/// What ForgeMaster and the overseer did lately, newest first.
private struct ForgeMasterLogCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let events = model.overseerLog.reversed().prefix(20)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Recent", subtitle: "What ForgeMaster did since \(Brand.name) opened").padding(Space.lg)
            if events.isEmpty {
                Text("Nothing yet. Handoffs, checks, reviews, answers, and queue starts are listed here.").kitType(.label, Ink.text2)
                    .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
            }
            ForEach(Array(events)) { event in
                HStack(spacing: Space.sm) {
                    Icon(.sparkle, size: 10).foregroundStyle(Ink.text3)
                    Text(event.text).kitType(.label).lineLimit(2)
                    Spacer(minLength: Space.sm)
                    Text(RelativeTime.short(event.at, now: model.now)).kitType(.meta, Ink.text3).fixedSize()
                }
                .padding(.horizontal, Space.lg).padding(.vertical, Space.xs).hairlineAbove()
            }
        }
        .card()
    }
}
