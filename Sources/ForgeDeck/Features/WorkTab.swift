import ForgeDeckKit
import SwiftUI

/// A product's work in one place, most urgent first: what runs now, what waits on the person, the backlog, and what
/// is done. Plans and Issues used to be two tabs, each with a form or a list on top of the work in progress.
struct WorkTab: View {
    @Environment(AppModel.self) private var model
    let product: Product

    var body: some View {
        let plans = (product.plans ?? []).reversed() as ReversedCollection<[FeaturePlan]>
        let running = plans.filter { $0.phase == .executing }
        let waiting = plans.filter { $0.phase == .ready || $0.phase == .planning }
        let done = PlanHistory.done(product.plans ?? [])
        let missing = plans.filter { $0.phase == .ready || $0.phase == .executing }
            .compactMap { plan -> (FeaturePlan, [String])? in
                let files = PlanInputs.missing(in: plan, root: product.primaryCheckout?.path)
                return files.isEmpty ? nil : (plan, files)
            }
        VStack(alignment: .leading, spacing: Space.lg) {
            header
            // A new project's plan waits here while the person picks skills.
            if (product.plans ?? []).contains(where: { $0.waitingForSkills == true }) { SkillsCard(product: product) }

            section("Now", count: running.count) {
                if running.isEmpty {
                    Text(waiting.isEmpty ? "Nothing is running. Start a plan with New Plan, or plan an item from the backlog."
                                         : "Nothing is running. A plan below is waiting for you.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        .padding(Space.lg)
                } else {
                    PlanRows(product: product, plans: running, style: .active, title: nil)
                }
            }

            if !waiting.isEmpty || !missing.isEmpty {
                section("Needs you", count: waiting.count + missing.count) {
                    ForEach(missing, id: \.0.id) { plan, files in
                        HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                            Icon(.alert, size: 13).foregroundStyle(Ink.warn).frame(width: 16)
                            Text(PlanInputs.message(files, plan: plan.name)).kitType(.label, Ink.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
                        .hairlineAbove()
                    }
                    if !waiting.isEmpty { PlanRows(product: product, plans: Array(waiting), title: nil) }
                }
            }

            IssuesTab(product: product, embedded: true).id(IssuesTab.startsOnDone)

            if !done.isEmpty {
                PlanHistoryCard(entries: done.map { (product, $0) }, showsProduct: false)
            }
        }
    }

    private var header: some View {
        let agent = AgentCatalog.name(model.portfolio.agentProgram(for: product))
        return HStack(spacing: Space.sm) {
            Text("Work").kitType(.section)
            Text("Plans run one task at a time; the backlog is what comes next.").kitType(.meta, Ink.text3)
            Spacer(minLength: Space.sm)
            Menu {
                ForEach(AuditPlans.focuses(for: product.kind), id: \.self) { focus in
                    Button(AuditPlans.title(focus) + "…") { model.planType = focus; model.sheet = .newPlan(product.id) }
                }
            } label: { Text("Audit") }
                .menuStyle(.button).buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .disabled(product.isDemo || !product.hasLocal)
                .help("\(agent) audits \(product.name) and writes a plan of fixes for you to review")
            Button("New Plan…") { model.planType = nil; model.sheet = .newPlan(product.id) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .disabled(product.isDemo || !product.hasLocal)
                .help("Write or paste a feature brief, or import a plan; \(agent) turns it into tasks you review")
        }
    }

    private func section<Content: View>(_ title: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.sm) {
                Text(title).kitType(.labelMedium, Ink.text2)
                if count > 0 { Text("\(count)").kitType(.meta, Ink.text3) }
            }
            .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            content()
        }
        .card()
    }
}

/// New Plan: the plan form in a sheet.
struct NewPlanSheet: View {
    @Environment(AppModel.self) private var model
    let productID: UUID

    var body: some View {
        SheetPanel(width: 640) {
            if let product = model.product(productID) {
                SheetHeader(icon: .checklist, title: "New Plan for \(product.name)",
                            message: "\(AgentCatalog.name(model.portfolio.agentProgram(for: product))) reads the code and writes the tasks. You review and edit them before anything is built.")
                PlanComposer(product: product) { model.sheet = nil }
                    .padding(.horizontal, Space.xl).padding(.bottom, Space.lg)
                SheetFooter {
                    Button("Close") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

/// Finished plans, kept until you delete one. Each shows on one line (when it finished, its tasks, the agents that ran
/// them); click a row to see its tasks and what each did. Used on a product's Work tab and on the ForgeMaster page.
struct PlanHistoryCard: View {
    @Environment(AppModel.self) private var model
    let entries: [(product: Product, plan: FeaturePlan)]
    /// The ForgeMaster page lists every product, so each row names its product.
    var showsProduct = true
    var subtitle = "Every finished plan stays here until you delete it"
    @State private var expanded: Set<UUID> = []
    @State private var showsAll = false
    private let shortList = 8

    var body: some View {
        let shown = showsAll ? entries : Array(entries.prefix(shortList))
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "History", subtitle: "\(entries.count) plan\(entries.count == 1 ? "" : "s") done · \(subtitle)").padding(Space.lg)
            if entries.isEmpty {
                Text("No plan has finished yet.").kitType(.label, Ink.text2).padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
            }
            ForEach(shown, id: \.plan.id) { entry in row(entry.product, entry.plan) }
            if entries.count > shortList {
                Button(showsAll ? "Show the latest \(shortList)" : "Show all \(entries.count)") { showsAll.toggle() }
                    .buttonStyle(.kit(.link))
                    .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hairlineAbove()
            }
        }
        .card()
    }

    private func row(_ product: Product, _ plan: FeaturePlan) -> some View {
        let open = expanded.contains(plan.id)
        let progress = plan.progress
        let agents = PlanHistory.agents(plan, default: plan.startedWith ?? model.portfolio.agentProgram(for: product))
        let meta = ["Done \(RelativeTime.short(plan.finishedAt, now: model.now))",
                    "\(progress.done) of \(progress.total) task\(progress.total == 1 ? "" : "s")"] + (agents.isEmpty ? [] : [agents.joined(separator: ", ")])
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Button {
                    if open { expanded.remove(plan.id) } else { expanded.insert(plan.id) }
                } label: {
                    HStack(spacing: Space.sm) {
                        Icon(open ? .chevronDown : .chevronRight, size: 9).foregroundStyle(Ink.text3).frame(width: 12)
                        Icon(.check, size: 11, weight: .semibold).foregroundStyle(Ink.ok)
                        if showsProduct { Text(product.name).kitType(.labelMedium, Ink.text2).lineLimit(1).fixedSize() }
                        Text(plan.name).kitType(.label, Ink.text).lineLimit(1).truncationMode(.tail)
                        if showsProduct, product.isDemo { DemoBadge() }
                        Spacer(minLength: Space.sm)
                        Text(meta.joined(separator: " · ")).kitType(.meta, Ink.text3).lineLimit(1).truncationMode(.head)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(showsProduct ? product.name + ", " : "")\(plan.name), \(meta.joined(separator: ", ")), \(open ? "expanded" : "collapsed")")
                Menu {
                    Button("Open") { model.sheet = .plan(productID: product.id, planID: plan.id) }
                    if showsProduct { Button("Show \(product.name)") { model.open(product, tab: .plans) } }
                    Button("Mark Open") { model.setPlanDone(plan, false, in: product) }
                    Divider()
                    Button("Delete", role: .destructive) { model.deletePlan(plan, from: product) }
                } label: { Icon(.more, size: 13) }
                    .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                    .disabled(product.isDemo)
                    .help("More for this plan").accessibilityLabel("More for the plan \(plan.name)")
            }
            if open {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let summary = plan.summary { Text(summary).kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true) }
                    ForEach(plan.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Group {
                                if step.isDone { Icon(.check, size: 10, weight: .bold).foregroundStyle(Ink.ok) }
                                else { Icon(.xmark, size: 9).foregroundStyle(Ink.text3) }
                            }
                            .frame(width: 12)
                            Text("\(plan.number(of: step))").kitType(.monoSmall, Ink.text3).help("Task \(step.id)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.shownTitle).kitType(.label, step.isDone ? Ink.text : Ink.text3)
                                    .strikethrough(!step.isDone, color: Ink.text3).fixedSize(horizontal: false, vertical: true)
                                if let summary = step.summary, !summary.isEmpty {
                                    Text(summary).kitType(.meta, Ink.text3).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                            if let done = step.doneAt { Text(RelativeTime.short(done, now: model.now)).kitType(.meta, Ink.text3).fixedSize() }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Button("Open Plan") { model.sheet = .plan(productID: product.id, planID: plan.id) }.buttonStyle(.kit(.link))
                }
                .padding(.leading, Space.xxl)
            }
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .hairlineAbove()
    }
}
