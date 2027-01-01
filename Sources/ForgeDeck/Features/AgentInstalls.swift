import AppKit
import ForgeDeckKit
import SwiftUI

extension AppModel {
    /// Downloads an agent's own installer and runs it in a terminal, where it can ask its questions. Nothing is
    /// installed when the agent is already here.
    func installAgent(_ program: String) {
        guard let installer = AgentInstaller.find(program), !installingAgents.contains(program) else { return }
        let name = AgentCatalog.name(program)
        if let found = ExecutableLocator.find(program) { return show("\(name) is installed at \(abbreviate(found.path)).") }
        installingAgents.insert(program)
        show("Downloading the \(name) installer…")
        Task {
            do {
                let folder = FileManager.default.temporaryDirectory.appending(path: "forgedeck-agents-\(UUID().uuidString)", directoryHint: .isDirectory)
                let script = try await installer.download(to: folder)
                guard let launch = TerminalLaunch.command(installer.arguments(script: script), kind: .command, title: "Install \(name)", in: NSHomeDirectory()) else {
                    throw AgentInstaller.DownloadFailed(name: name, homepage: installer.homepage)
                }
                let session = terminals.open(launch, productID: nil, checkoutID: nil)
                session.onExit = { _ in
                    try? FileManager.default.removeItem(at: folder)
                    self.agentInstallEnded(program)
                }
                record("agent.install", detail: "agent=\(program) source=\(installer.script.host ?? "")")
                NSApp.windows.first { $0.canBecomeMain && $0.identifier?.rawValue.contains("Settings") != true }?.makeKeyAndOrderFront(nil)
                show("The \(name) installer is open in a terminal.")
            } catch {
                installingAgents.remove(program)
                show(error.localizedDescription, isError: true)
            }
        }
    }

    /// Looks for the agent again when its installer ends: the file on disk decides, not the exit code.
    func agentInstallEnded(_ program: String) {
        installingAgents.remove(program)
        let name = AgentCatalog.name(program)
        if ExecutableLocator.find(program) != nil {
            show("\(name) is installed. Start it once to sign in.")
            refreshUsage(checkLimits: true)
        } else {
            show("\(name) is not installed. The terminal shows why.", isError: true)
        }
    }
}

/// Settings › Launching: which agents are on this Mac, and a button that installs a missing one.
struct AgentInstallsSection: View {
    @Environment(AppModel.self) private var model

    private func path(_ spec: AgentSpec) -> String? {
        model.missingAgentsPreview.contains(spec.program) ? nil : ExecutableLocator.find(spec.program).map { abbreviate($0.path) }
    }

    var body: some View {
        Section {
            ForEach(AgentCatalog.all) { spec in
                LabeledContent {
                    if model.installingAgents.contains(spec.program) {
                        HStack(spacing: Space.sm) { ProgressView().controlSize(.small); Text("Installing…") }
                    } else if path(spec) != nil {
                        Text("Installed").foregroundStyle(.secondary)
                    } else if let installer = AgentInstaller.find(spec.program) {
                        Button("Install") { model.installAgent(spec.program) }
                            .help("Runs \(installer.documentedCommand)").accessibilityLabel("Install \(spec.name)")
                    } else if let page = spec.homepage.flatMap(URL.init(string:)) {
                        Link("Get It…", destination: page).accessibilityLabel("Get \(spec.name)")
                    }
                } label: {
                    Text(spec.name)
                    if let path = path(spec) {
                        Text(path)
                    } else if let installer = AgentInstaller.find(spec.program) {
                        Text(installer.documentedCommand).textSelection(.enabled)
                    }
                }
            }
        } header: { Text("Agents on this Mac") } footer: {
            Text("Install downloads the vendor's own script and runs it in a terminal in \(Brand.name), where you can read its output and answer its questions. Start the agent once afterwards to sign in.")
        }
    }
}
