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
            .task { await model.checkHostSetup() }
            .task(id: alias) { if model.remoteHost == nil { await model.checkSendSetup(alias: alias) } }
    }

    /// One setup step: its number and name, a check or its status in words, and its buttons.
    private func step<Buttons: View>(_ number: Int, _ title: String, done: Bool, status: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        LabeledContent {
            HStack {
                Text(status).foregroundStyle(done ? Ink.ok : .secondary).lineLimit(2)
                buttons()
            }
        } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle").foregroundStyle(done ? Ink.ok : Ink.text3)
                Text(title)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number), \(title): \(done ? "done" : status)")
    }

    private func connectStatus(_ setup: RemoteSetupStatus) -> String {
        if alias.isEmpty { return "Type the other Mac's host" }
        if setup.checking { return "Checking…" }
        if setup.connects == true { return "Connects without a password" }
        if setup.hostKeyKnown == false { return "Not connected yet" }
        return setup.connectProblem ?? "Not checked"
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
                let setup = model.remoteSetup
                LabeledContent("Other Mac") {
                    HStack {
                        TextField("", text: $alias, prompt: Text("other-mac.local")).frame(width: 180) // grid: ok field width
                            .onSubmit { Task { await model.checkSendSetup(alias: alias) } }
                        if !hosts.isEmpty {
                            Menu("SSH Hosts") { ForEach(hosts, id: \.self) { host in Button(host) { alias = host; Task { await model.checkSendSetup(alias: host) } } } }.fixedSize()
                        }
                    }
                }
                step(1, "SSH key", done: setup.publicKey != nil,
                     status: setup.publicKey.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? (setup.keyChecked ? "None yet" : "Checking…")) {
                    if setup.publicKey == nil {
                        Button("Create Key…") { model.createSSHKey(alias: alias) }
                            .help("Runs ssh-keygen in ForgeDeck's terminal. Choose a passphrase there; macOS can keep it in the Keychain.")
                    }
                }
                step(2, "Connect", done: setup.connects == true, status: connectStatus(setup)) {
                    Button(setup.connects == true ? "Check" : "Check Again") { Task { await model.checkSendSetup(alias: alias) } }
                        .disabled(alias.isEmpty || setup.checking)
                    if setup.connects != true {
                        Button("Connect…") { model.installSSHKey(alias: alias) }
                            .disabled(alias.isEmpty || setup.publicKey == nil)
                            .help("Runs ssh-copy-id in ForgeDeck's terminal: compare the other Mac's fingerprint, type yes, then its password once. Your key is copied there; nothing is stored here.")
                    }
                }
                step(3, "Pair", done: false, status: "Type the code the other Mac shows") {
                    TextField("", text: $code, prompt: Text("XXXXX-XXXXX")).frame(width: 150).font(.body.monospaced()) // grid: ok field width
                    Button("Pair") { Task { await model.pairRemote(alias: alias, code: code); if model.remoteHost != nil { code = "" } } }
                        .disabled(model.remoteBusy || alias.isEmpty || RemotePairing.normalize(code).count != RemotePairing.length)
                }
            }
        } header: { Text("Send work to another Mac") } footer: {
            Text("Offload work to any other Mac you own: run plans and agents there, send it prompts, issues, secrets, and whole projects, and follow its terminals from this Mac. First set up the other Mac under Let other Macs send work here, on that Mac. Then: make an SSH key, connect once (compare the fingerprint with the one the other Mac shows), and pair with its code. This Mac's token stays in the Keychain; the other Mac keeps only its hash.")
        }
    }

    // MARK: Other Macs send work here

    @ViewBuilder private var hostSection: some View {
        Section {
            let setup = model.remoteSetup
            step(1, "Remote Login", done: setup.remoteLoginOn == true,
                 status: setup.remoteLoginOn.map { $0 ? "On" : "Off" } ?? "Checking…") {
                if setup.remoteLoginOn != true {
                    Button("Open Sharing Settings") { model.openSharingSettings() }
                        .help("Turn on Remote Login in System Settings › General › Sharing. macOS asks for an administrator there; apps can't turn it on.")
                }
                Button("Check") { Task { await model.checkHostSetup() } }
            }
            step(2, "Command line", done: model.cliInstalledPath != nil,
                 status: model.cliInstalledPath == nil ? "Not linked" : "~/.local/bin/\(Brand.cliName)") {
                if model.cliInstalledPath == nil { Button("Link Command Line") { model.installCLI() } }
            }
            LabeledContent("Host key") {
                Text(setup.hostFingerprint ?? (setup.remoteLoginOn == false ? "Turn on Remote Login first" : "Checking…"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    .help("When the other Mac connects the first time, it shows this fingerprint. Accept only if they match.")
            }
            @Bindable var bindable = model
            Picker("A new Mac may", selection: $bindable.pairingAccess) {
                ForEach(RemoteAccess.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(RemoteAccess.allCases.map { "\($0.title): \($0.summary)" }.joined(separator: "\n"))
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
                        Picker("Access for \(mac.name)", selection: Binding(get: { mac.level }, set: { model.setAccess($0, for: mac) })) {
                            ForEach(RemoteAccess.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        .help(mac.level.summary)
                        Toggle("Accept Secrets", isOn: Binding(get: { mac.takesSecrets }, set: { model.setAcceptsSecrets($0, for: mac) }))
                            .toggleStyle(.checkbox)
                            .help("\(mac.name) may send secrets into this Mac's Keychain, so plans here can use them. It asks for Touch ID there; names only go in the audit log.")
                        Button("Revoke", role: .destructive) { model.revokePairedMac(mac) }
                            .help("\(mac.name) can no longer send work here. Pairing again needs a new code.")
                    }
                }
            }
        } header: { Text("Let other Macs send work here") } footer: {
            Text("You choose what each paired Mac may do. See only: products, plans, tasks, issues, and what agents print. Add work: also add and edit issues and plan steps. Run plans: also start, pause, and restart plans and tasks, answer a waiting agent, and run approved local actions. Run plans also has agents draft plans and run them unattended, sends prompts to a product's agents, and receives projects that Mac transfers here. No level reads secrets, deletes plans or products, runs production or remote-write actions, or types into a shell. Accept Secrets lets that Mac send secrets into this Mac's Keychain; it never reads them back. Each request arrives over SSH as you and is in the audit log.")
        }
    }
}
