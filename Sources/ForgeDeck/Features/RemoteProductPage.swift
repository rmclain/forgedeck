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
        .accessibilityLabel("\(product.name) on \(model.remoteHost?.hostName ?? "the remote Mac"), \(product.status ?? "")"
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
                Text(readLine).kitType(.meta, Ink.text3)
            }
            Spacer(minLength: Space.sm)
            IconButton(.sync, label: "Read \(host) again") { Task { await model.refreshRemote() } }
                .help("Read \(host) again. This page also reads it every few seconds.")
                .disabled(model.remoteBusy)
        }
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
