import ForgeDeckKit
import Foundation

// One agent session across the products of a sidebar group. Before it starts, ForgeDeck brings each product's graphify
// graph up to date (code only: no model, no AI cost) and merges them into one graph for the group, so the agent can
// look things up instead of reading files. GROUP.md and the session folder live in ForgeDeck's data folder.

extension AppModel {
    /// The group's products, each with its graph state. Snapshots show prepared members instead.
    func groupMembers(_ group: String) -> [GroupMember] {
        groupMembersOverride ?? GroupContext.members(of: group, portfolio: portfolio, cache: cache)
    }

    /// Groups that have at least one product, in sidebar order.
    var groupsWithProducts: [String] {
        portfolio.groups.filter { name in activeProducts.contains { $0.group == name } }
    }

    var graphifyURL: URL? { graphifyProgram ?? ExecutableLocator.find("graphify") }
    var graphifyInstalled: Bool { graphifyURL != nil }

    func openGroupAgent(_ group: String) {
        guard groupMembers(group).contains(where: { $0.unavailable == nil }) else {
            return show("\(group) has no product with code on this Mac.", isError: true)
        }
        paletteOpen = false
        sheet = .groupAgent(group)
    }

    /// Installs graphify from the Toolbox catalog, for the group sheet.
    func installGraphify() {
        guard let spec = Toolbox.catalog.first(where: { $0.id == "graphify" }) else { return }
        Task { await installNow(spec) }
    }

    /// Graphs what needs it, writes GROUP.md, and starts the agent in the group's folder with every chosen checkout readable.
    func startGroupAgent(_ group: String, products chosen: Set<UUID>, program: String, model chosenModel: String?, prompt: String) {
        guard groupLaunch == nil else { return }
        let members = groupMembers(group).filter { chosen.contains($0.id) && $0.unavailable == nil }
        guard !members.isEmpty else { return show("Choose at least one product with code on this Mac.", isError: true) }
        guard let url = ExecutableLocator.find(program) else {
            return show("\(AgentCatalog.name(program)) is not installed. Choose another agent.", isError: true)
        }
        let agentModel = AgentModelOption.clean(chosenModel)
        groupLaunch = (group, "Preparing…")
        Task {
            defer { groupLaunch = nil }
            let failed = await updateGroupGraphs(group, members: members)
            let fresh = groupMembers(group).filter { chosen.contains($0.id) && $0.unavailable == nil }
            let merged = await mergeGroupGraphs(group, members: fresh)
            let bundle: AgentContextBundle
            do {
                bundle = try GroupContext.write(group: group, members: fresh, cache: cache, location: contextLocation, mergedGraph: merged)
            } catch {
                return show("Could not write the group context: \(error.localizedDescription)", isError: true)
            }
            let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let command = bundle.command(program: url, model: agentModel, message: text.isEmpty ? nil : text)
            let names = fresh.map(\.product.name)
            var started = false
            if terminalsInApp {
                groupLaunch = (group, "Starting \(AgentCatalog.name(program))…")
                started = runInTerminal(command, kind: .agent, title: "\(AgentCatalog.name(program)) · \(group)", product: nil, checkout: nil,
                                        directory: bundle.workingDirectory, banner: bundle.banner(product: "\(group) (\(names.count) products)", program: program))
            } else {
                let outcome = await launcher.run(command: command, in: bundle.workingDirectory, terminalBundleID: terminalForCommands)
                started = outcome.didOpen
                if !started { report(outcome, success: "") }
            }
            guard started else { return }
            sheet = nil
            record("group.agent", detail: "group=\(group) products=\(names.joined(separator: ",")) agent=\(program) model=\(agentModel ?? "default") merged=\(merged != nil) graph_failed=\(failed.joined(separator: ","))")
            show(failed.isEmpty ? "Started \(AgentCatalog.name(program)) for \(group): \(names.joined(separator: ", "))"
                                : "Started \(AgentCatalog.name(program)) for \(group). No graph for \(failed.joined(separator: ", ")): the agent reads its files directly.")
        }
    }

    /// Builds or updates the graph of each member whose graph is missing or from an older commit. Returns the products that failed.
    func updateGroupGraphs(_ group: String, members: [GroupMember]) async -> [String] {
        guard let graphify = graphifyURL else { return [] }
        let due = members.filter { $0.graph.needsUpdate }
        var failed: [String] = []
        for (index, member) in due.enumerated() {
            guard let checkout = member.checkout else { continue }
            groupLaunch = (group, "Graphing \(member.product.name) (\(index + 1) of \(due.count)), code only…")
            let ok: Bool
            do {
                let result = try await groupGraphRunner.run(GroupGraphs.updateRequest(graphify: graphify, checkout: checkout.path))
                ok = result.exitCode == 0 && !result.timedOut
            } catch {
                ok = false
            }
            if !ok { failed.append(member.product.name) }
            record("group.graph", product: member.product, detail: "group=\(group) checkout=\(checkout.name) was=\(member.graph.rawValue)", outcome: ok ? "ok" : "failed")
        }
        return failed
    }

    /// Merges the members' graphs into the group's graph when two or more exist. An old merged graph is removed otherwise.
    func mergeGroupGraphs(_ group: String, members: [GroupMember]) async -> URL? {
        let output = contextLocation.groupGraph(group)
        let graphs = members.compactMap { $0.checkout?.path }.map { GroupGraphs.graphFile($0).path }.filter { FileManager.default.fileExists(atPath: $0) }
        guard graphs.count >= 2, let graphify = graphifyURL else {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        groupLaunch = (group, "Merging \(graphs.count) graphs for \(group)…")
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let result = try await groupGraphRunner.run(GroupGraphs.mergeRequest(graphify: graphify, graphs: graphs, output: output))
            guard result.exitCode == 0, !result.timedOut, FileManager.default.fileExists(atPath: output.path) else {
                try? FileManager.default.removeItem(at: output)
                return nil
            }
            return output
        } catch {
            return nil
        }
    }
}
