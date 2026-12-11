import ForgeDeckKit
import SwiftUI

/// A product's work in one place, most urgent first: what runs now, what waits on the person, the backlog, and what
/// is done. Plans and Issues used to be two tabs, each with a form or a list on top of the work in progress.
struct WorkTab: View {
    @Environment(AppModel.self) private var model
    let product: Product
    @State private var showDone = false

    var body: some View {
        let plans = (product.plans ?? []).reversed() as ReversedCollection<[FeaturePlan]>
        let running = plans.filter { $0.phase == .executing }
        let waiting = plans.filter { $0.phase == .ready || $0.phase == .planning }
        let done = plans.filter { $0.phase == .done }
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
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        showDone.toggle()
                    } label: {
                        HStack(spacing: Space.sm) {
                            Icon(showDone ? .chevronDown : .chevronRight, size: 9).foregroundStyle(Ink.text3)
                            Text("Done").kitType(.labelMedium, Ink.text2)
                            Text("\(done.count) plan\(done.count == 1 ? "" : "s")").kitType(.meta, Ink.text3)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showDone ? "Hide done plans" : "Show \(done.count) done plans")
                    if showDone { PlanRows(product: product, plans: Array(done), title: nil) }
                }
                .card()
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
