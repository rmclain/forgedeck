import ForgeDeckKit
import SwiftUI

/// Starts one agent session across a sidebar group's products. Each product's graph is brought up to date first
/// (code only, no AI cost), so the agent looks things up instead of reading files.
struct GroupAgentSheet: View {
    @Environment(AppModel.self) private var model
    let group: String
    @State private var chosen: Set<UUID> = []
    @State private var program = ""
    @State private var agentModel: String?
    @State private var prompt = ""

    var body: some View {
        let members = model.groupMembers(group)
        let available = members.filter { $0.unavailable == nil }
        let picked = available.filter { chosen.contains($0.id) }
        let due = picked.filter { $0.graph.needsUpdate }
        let launching = model.groupLaunch?.group == group
        SheetPanel(width: 600) {
            SheetHeader(icon: .sparkle, title: "Agent for \(group)",
                        message: "One agent session across these products. Their code is readable, and the agent asks each product's graph before reading files, for faster lookups and fewer tokens.")
            VStack(alignment: .leading, spacing: Space.lg) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(members) { member in row(member) }
                }
                graphNote(picked: picked, due: due)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Prompt").kitType(.labelMedium, Ink.text2)
                    promptField
                    Text("Optional. Leave it empty to start the agent and type there.").kitType(.meta, Ink.text3)
                }
                if let step = model.groupLaunch, step.group == group {
                    HStack(spacing: Space.sm) {
                        ProgressView().controlSize(.small)
                        Text(step.step).kitType(.label, Ink.text2).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, Space.xl)
            SheetFooter(note: "\(picked.count) of \(available.count) product\(available.count == 1 ? "" : "s")") {
                agentMenu
                Button("Cancel") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
                Button("Start") {
                    model.startGroupAgent(group, products: chosen, program: program, model: agentModel, prompt: prompt)
                }
                .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty || launching || program.isEmpty)
                .help(due.isEmpty ? "Start the agent" : "Update \(due.count) graph\(due.count == 1 ? "" : "s"), then start the agent")
            }
        }
        .onAppear {
            chosen = Set(available.map(\.id))
            program = model.portfolio.agentProgram(for: nil)
            agentModel = model.portfolio.agentModel(for: nil, program: program)
        }
    }

    private func row(_ member: GroupMember) -> some View {
        let unavailable = member.unavailable
        return Toggle(isOn: Binding(get: { chosen.contains(member.id) },
                                    set: { if $0 { chosen.insert(member.id) } else { chosen.remove(member.id) } })) {
            HStack(spacing: Space.sm) {
                ProjectIcon(member.product, size: 18)
                Text(member.product.name).kitType(.bodyMedium, unavailable == nil ? Ink.text : Ink.text3).lineLimit(1)
                Spacer(minLength: Space.sm)
                if let unavailable {
                    Text(unavailable).kitType(.label, Ink.text3).lineLimit(1)
                } else {
                    StatusPill(member.graph.title, tone: member.graph.tone)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(unavailable != nil)
        .padding(.vertical, Space.xs)
        .accessibilityLabel("\(member.product.name), " + (unavailable ?? member.graph.title))
    }

    @ViewBuilder
    private func graphNote(picked: [GroupMember], due: [GroupMember]) -> some View {
        let notIgnored = picked.compactMap { member in member.checkout.flatMap { GroupGraphs.isIgnored($0.path) ? nil : member.product.name } }
        VStack(alignment: .leading, spacing: Space.xs) {
            if !model.graphifyInstalled {
                HStack(spacing: Space.sm) {
                    Icon(.info, size: 12).foregroundStyle(Ink.text3)
                    Text("graphify isn't installed, so the agent reads files directly.").kitType(.label, Ink.text2)
                    Spacer(minLength: Space.sm)
                    Button("Install graphify") { model.installGraphify() }.buttonStyle(.kit(.secondary))
                        .disabled(model.installingTools.contains("graphify"))
                }
            } else if !due.isEmpty {
                noteLine(.sync, "Start updates \(due.count) graph\(due.count == 1 ? "" : "s") first (\(due.map(\.product.name).joined(separator: ", "))): code only, no AI cost.")
            } else if !picked.isEmpty {
                noteLine(.check, "Every graph is current.")
            }
            if model.graphifyInstalled, !notIgnored.isEmpty {
                noteLine(.alert, "graphify-out/ isn't in .gitignore for \(notIgnored.joined(separator: ", ")), so Git shows the graph as new files.")
            }
        }
    }

    private func noteLine(_ icon: KitIcon, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Icon(icon, size: 11).foregroundStyle(Ink.text3)
            Text(text).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var promptField: some View {
        ZStack(alignment: .topLeading) {
            if prompt.isEmpty {
                Text("What to do across these products").kitType(.body, Ink.text3)
                    .padding(.horizontal, Space.sm).padding(.vertical, Space.sm).allowsHitTesting(false)
            }
            TextEditor(text: $prompt).font(KitType.body.font).scrollContentBackground(.hidden).padding(Space.xs)
                .accessibilityLabel("Prompt for the agent")
        }
        .frame(height: 96)
        .background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
    }

    private var agentMenu: some View {
        AgentModelMenu(product: nil, action: { chosenProgram, chosenModel in
            program = chosenProgram
            agentModel = chosenModel
        }) {
            Text(AgentCatalog.name(program) + (agentModel.map { " · \($0)" } ?? "")).kitType(.label)
        }
        .fixedSize()
        .help("The agent and model for this session")
    }
}
