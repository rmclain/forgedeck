import ForgeDeckKit
import SwiftUI

/// Overview's Agents card: every plan task running here, what its agent is doing in words, how much usage that agent
/// has left, and the overseer's suggestion when one waits on the person. The queue and the latest overseer note sit
/// under the rows. Hidden when there is nothing to show.
struct AgentsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = model.agentBoard
        let settings = model.overseerSettings
        if !rows.isEmpty || !settings.queue.isEmpty || !model.overseerLog.isEmpty || !model.groupProposals.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.sm) {
                    Text("Agents").kitType(.section)
                    let waiting = rows.filter(\.state.needsPerson).count
                    Text(rows.isEmpty ? "None running" : "\(rows.count) task\(rows.count == 1 ? "" : "s")" + (waiting > 0 ? " · \(waiting) waiting on you" : ""))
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
                if !settings.queue.isEmpty { QueueStrip().hairlineAbove() }
                if let last = model.overseerLog.last {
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
            if let product = model.product(row.productID) { ProjectIcon(product, size: 24) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.sm) {
                    Text(row.productName).kitType(.bodyMedium).lineLimit(1)
                    Text(row.isReview ? row.stepTitle : "Task \(row.stepID) · \(row.stepTitle)").kitType(.label, Ink.text2).lineLimit(1).truncationMode(.tail)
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
        .accessibilityLabel("\(row.productName), task \(row.stepID), \(AgentCatalog.name(row.program)), \(row.state.title)")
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
        if row.sessionID != nil, !row.isReview, !row.isDemo, !others.isEmpty {
            Menu {
                ForEach(others) { spec in
                    let left = AgentHeadroom.left(spec.program, usage: model.usage, now: model.now)
                    Button("\(spec.name)" + (left.map { " · \(Int($0))% left" } ?? "")) { model.continueTask(row, with: spec.program) }
                }
            } label: { Icon(.handoff, size: 12) }
                .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                .help("Continue task \(row.stepID) with another agent").accessibilityLabel("Continue task \(row.stepID) with another agent")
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
            Toggle("Run the product's check command when a task reports done", isOn: binding(\.verifyTasks))
            Toggle("Have another agent review each finished task", isOn: binding(\.reviewTasks))
        } header: { Text("Before the plan moves on") } footer: {
            Text("The check command is the approved action chosen in a product's Settings tab, or one named test or check. A failed check sends the task back to its agent with the output. A review's important findings become a new step right after the task.")
        }
        Section {
            Toggle("Answer a stopped task from decisions already made", isOn: binding(\.answerFromMemory))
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

    private func move(_ program: String, by offset: Int) {
        var order = model.overseerSettings.order
        guard let index = order.firstIndex(of: program) else { return }
        let target = min(max(0, index + offset), order.count - 1)
        order.swapAt(index, target)
        model.overseerSettings.failoverOrder = order
    }
}
