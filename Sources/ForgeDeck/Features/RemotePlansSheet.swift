import ForgeDeckKit
import SwiftUI

/// Remote Plans: the paired Mac's products and open plans. Add an issue to a product, or a step to a plan; the other
/// Mac runs them. Nothing here starts an agent.
struct RemotePlansSheet: View {
    @Environment(AppModel.self) private var model
    /// The plan whose new-step field is open, and what is typed in it.
    @State private var addingTo: UUID?
    @State private var stepTitle = ""
    @State private var stepDetail = ""
    /// The product whose issue field is open, and its text.
    @State private var issueFor: String?
    @State private var issueText = ""

    var body: some View {
        let host = model.remoteHost?.hostName ?? "the other Mac"
        SheetPanel(width: 620) {
            SheetHeader(icon: .laptop, title: "Plans on \(host)",
                        message: model.remoteHost == nil ? "No Mac is paired. Pair one in Settings › Remote Mac."
                            : "Add issues and plan steps to the Mac that runs your plans. \(host) shows each one as it arrives.")
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    if let problem = model.remoteProblem {
                        ErrorState(title: "Can't reach \(host)", detail: problem, retry: { Task { await model.refreshRemote() } })
                    } else if model.remoteBusy, model.remoteProducts.isEmpty {
                        LoadingState(label: "Asking \(host)…")
                    } else if model.remoteProducts.isEmpty {
                        EmptyState(icon: .projects, title: "No products", message: "\(host) has no products yet.", compact: true)
                    }
                    ForEach(model.remoteProducts) { product in productCard(product) }
                }
                .padding(.horizontal, Space.xl).padding(.bottom, Space.sm)
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
            SheetFooter(note: model.remoteCheckedAt.map { "Read \(RelativeTime.short($0, now: model.now))" } ?? "") {
                Button("Refresh") { Task { await model.refreshRemote() } }.buttonStyle(.kit(.secondary)).disabled(model.remoteBusy || model.remoteHost == nil)
                Button("Done") { model.sheet = nil }.buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .task { if model.remoteHost != nil { await model.refreshRemote() } }
    }

    private func productCard(_ product: RemoteProduct) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.sm) {
                Text(product.name).kitType(.bodyMedium).lineLimit(1)
                Text("\(product.openIssues) open issue\(product.openIssues == 1 ? "" : "s")").kitType(.meta, Ink.text3)
                Spacer(minLength: Space.sm)
                Button("Add Issue") { issueFor = product.slug; issueText = "" }.buttonStyle(.kit(.ghost, compact: true))
            }
            .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
            if issueFor == product.slug {
                HStack(spacing: Space.sm) {
                    KitField(placeholder: "What did you notice? The first line is the title.", text: $issueText)
                        .onSubmit { sendIssue(product) }
                    Button("Send") { sendIssue(product) }.buttonStyle(.kit(.secondary, compact: true))
                        .disabled(issueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.remoteBusy)
                }
                .padding(.horizontal, Space.md).padding(.bottom, Space.sm)
            }
            if product.plans.isEmpty {
                Text("No plan is ready or running.").kitType(.meta, Ink.text3).padding(.horizontal, Space.md).padding(.bottom, Space.sm)
            }
            ForEach(product.plans) { plan in planRow(plan, product: product) }
        }
        .card()
    }

    private func planRow(_ plan: RemotePlan, product: RemoteProduct) -> some View {
        let done = plan.steps.filter(\.done).count
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Icon(.checklist, size: 12).foregroundStyle(Ink.accent)
                Text(plan.name).kitType(.label).lineLimit(1)
                TagBadge(plan.phase == "executing" ? "Running" : "Ready", tone: plan.phase == "executing" ? .accent : .muted)
                Spacer(minLength: Space.sm)
                Text("\(done) of \(plan.steps.count) done").kitType(.meta, Ink.text3)
                Button("Add Step") { addingTo = plan.id; stepTitle = ""; stepDetail = "" }.buttonStyle(.kit(.ghost, compact: true))
            }
            ForEach(plan.steps, id: \.id) { step in
                HStack(spacing: Space.sm) {
                    Group {
                        if step.done { Icon(.check, size: 10, weight: .bold).foregroundStyle(Ink.ok) } else { Icon(.chevronRight, size: 8).foregroundStyle(Ink.text3) }
                    }
                    .frame(width: 12)
                    Text("\((plan.steps.firstIndex { $0.id == step.id } ?? 0) + 1)").kitType(.monoSmall, Ink.text3).help("Task \(step.id)")
                    Text(step.title).kitType(.meta, step.done ? Ink.text3 : Ink.text2).lineLimit(1)
                }
                .padding(.leading, Space.lg)
            }
            if addingTo == plan.id {
                VStack(alignment: .leading, spacing: Space.xs) {
                    KitField(placeholder: "Step title", text: $stepTitle)
                    KitField(placeholder: "Detail and how to check it (optional)", text: $stepDetail)
                    HStack {
                        Spacer()
                        Button("Cancel") { addingTo = nil }.buttonStyle(.kit(.ghost, compact: true))
                        Button("Add to Plan") {
                            Task {
                                if await model.addRemoteStep(stepTitle, detail: stepDetail, plan: plan, slug: product.slug) { addingTo = nil }
                            }
                        }
                        .buttonStyle(.kit(.secondary, compact: true))
                        .disabled(stepTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.remoteBusy)
                    }
                }
                .padding(.leading, Space.lg).padding(.top, Space.xs)
            }
        }
        .padding(.horizontal, Space.md).padding(.vertical, Space.sm)
        .hairlineAbove()
    }

    private func sendIssue(_ product: RemoteProduct) {
        let text = issueText
        Task {
            if await model.addRemoteIssue(text, slug: product.slug) {
                issueFor = nil
                model.show("Sent \u{201C}\(ProductIssues.make(from: text)?.title ?? "the issue")\u{201D} to \(product.name).")
                await model.refreshRemote()
            }
        }
    }
}
