import ForgeDeckKit
import SwiftUI

/// Settings › Remote Mac. Top: send work to another Mac (pair with its code). Bottom: let other Macs send work here
/// (show a code, see and revoke paired Macs).
struct RemoteMacSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var alias = ""
    @State private var code = ""

    var body: some View {
        sendSection
        hostSection
    }

    // MARK: This Mac sends work

    @ViewBuilder private var sendSection: some View {
        Section {
            if let link = model.remoteHost {
                LabeledContent("Paired with") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(link.hostName) (\(link.alias))")
                        Text(model.remoteProblem ?? model.remoteCheckedAt.map { "\(model.remoteProducts.count) products · checked \(RelativeTime.short($0, now: model.now))" }
                             ?? "Not checked yet")
                            .font(.caption).foregroundStyle(model.remoteProblem == nil ? .secondary : Ink.warn)
                    }
                }
                LabeledContent("") {
                    HStack {
                        Button("Check Connection") { Task { await model.refreshRemote() } }.disabled(model.remoteBusy)
                        Button("Remote Plans…") { model.sheet = .remotePlans }
                        Button("Unpair", role: .destructive) { Task { await model.unpairRemote() } }.disabled(model.remoteBusy)
                    }
                }
            } else {
                let hosts = SSHConfig.load().map(\.alias)
                LabeledContent("Other Mac") {
                    HStack {
                        TextField("", text: $alias, prompt: Text("mini.local")).frame(width: 180) // grid: ok field width
                        if !hosts.isEmpty {
                            Menu("SSH Hosts") { ForEach(hosts, id: \.self) { host in Button(host) { alias = host } } }.fixedSize()
                        }
                    }
                }
                LabeledContent("Pairing code") {
                    HStack {
                        TextField("", text: $code, prompt: Text("XXXXX-XXXXX")).frame(width: 180).font(.body.monospaced()) // grid: ok field width
                        Button("Pair") { Task { await model.pairRemote(alias: alias, code: code); if model.remoteHost != nil { code = "" } } }
                            .disabled(model.remoteBusy || alias.isEmpty || RemotePairing.normalize(code).count != RemotePairing.length)
                    }
                }
            }
        } header: { Text("Send work to another Mac") } footer: {
            Text("For an always-on Mac that runs your plans. From this Mac, Issue Notes and Remote Plans add issues and plan steps there. ForgeDeck connects with your own SSH setup: turn on Remote Login on the other Mac, connect once in Terminal (ssh mini.local) to check and accept its host key, and use a key in your SSH agent. On the other Mac, press Pair a Mac below and type the code it shows. This Mac's token stays in the Keychain; the other Mac keeps only its hash.")
        }
    }

    // MARK: Other Macs send work here

    @ViewBuilder private var hostSection: some View {
        Section {
            if let live = model.livePairingCode {
                LabeledContent("Pairing code") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(live.display).font(.title2.monospaced().weight(.semibold)).textSelection(.disabled)
                            .accessibilityLabel("Pairing code \(live.display.map(String.init).joined(separator: " "))")
                        Text("Works once · expires \(RelativeTime.short(live.expires, now: model.now)) · \(live.attemptsLeft) tries")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("") { Button("Cancel") { model.cancelPairing() } }
            } else {
                LabeledContent("Pair a Mac") {
                    Button("Show Pairing Code") { model.startPairing() }
                        .help("Shows a one-time code for 10 minutes. Type it on the other Mac in Settings › Remote Mac.")
                }
            }
            if model.pairedMacs.isEmpty {
                LabeledContent("Paired Macs") { Text("None").foregroundStyle(.secondary) }
            }
            ForEach(model.pairedMacs) { mac in
                LabeledContent(mac.name) {
                    HStack {
                        Text(mac.lastSeen.map { "last call \(RelativeTime.short($0, now: model.now))" } ?? "paired \(RelativeTime.short(mac.pairedAt, now: model.now))")
                            .foregroundStyle(.secondary)
                        Button("Revoke", role: .destructive) { model.revokePairedMac(mac) }
                            .help("\(mac.name) can no longer send work here. Pairing again needs a new code.")
                    }
                }
            }
        } header: { Text("Let other Macs send work here") } footer: {
            Text("A paired Mac may list this Mac's products and open plans, add issues, and add plan steps. It can't start agents, run commands, read secrets, or delete anything. Each request arrives over SSH as you, so it also needs your Mac's Remote Login and keys. Every request is in the audit log.")
        }
    }
}
