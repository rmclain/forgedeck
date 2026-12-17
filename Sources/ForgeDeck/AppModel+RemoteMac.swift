import AppKit
import ForgeDeckKit
import Foundation

// Remote Mac: offload work to any other Mac. On the host (the Mac that runs the work): a one-time pairing code, the paired
// Macs, and the requests they send through `forgedeck remote serve`. On the sending Mac: pairing with a host, its products
// and open plans, and sending it issues and plan steps. RemotePairing in the kit holds the checks.

/// A note the Issue Notes panel sent to the remote Mac.
struct RemoteNoteEntry: Identifiable, Hashable {
    var id = UUID()
    var slug: String
    var title: String
    var at: Date
}

/// What Settings › Remote Mac last found about the SSH setup. nil: not checked yet.
struct RemoteSetupStatus: Equatable {
    var remoteLoginOn: Bool?
    var hostFingerprint: String?
    var publicKey: String?
    var keyChecked = false
    /// The other Mac's host key is in known_hosts.
    var hostKeyKnown: Bool?
    /// An SSH connection to the other Mac works without a password.
    var connects: Bool?
    var connectProblem: String?
    var checking = false
}

extension AppModel {
    var thisMacName: String { Host.current().localizedName ?? "This Mac" }

    // MARK: Host: pairing and paired Macs

    var pairedMacs: [PairedMac] { portfolio.settings.pairedMacs ?? [] }

    /// The paired list without one Mac; nil when none are left.
    private func remainingMacs(without id: UUID) -> [PairedMac]? {
        let rest = pairedMacs.filter { $0.id != id }
        return rest.isEmpty ? nil : rest
    }

    /// Shows a fresh one-time code to type on the other Mac. Replaces any code already showing.
    func startPairing() {
        pairingCode = RemotePairing.makeCode(now: .now)
        record("remote.pair.code", detail: "expires=\(Int(RemotePairing.lifetime))s")
    }

    func cancelPairing() {
        guard pairingCode != nil else { return }
        pairingCode = nil
        record("remote.pair.cancel")
    }

    /// The code still showing, or nil once it expired or was used.
    var livePairingCode: PairingCode? {
        guard let code = pairingCode, code.expires > now else { return nil }
        return code
    }

    /// Sets what a paired Mac may do here.
    func setAccess(_ access: RemoteAccess, for mac: PairedMac) {
        guard let index = portfolio.settings.pairedMacs?.firstIndex(where: { $0.id == mac.id }) else { return }
        portfolio.settings.pairedMacs?[index].access = access
        save()
        record("remote.access", detail: "device=\(mac.name) access=\(access.rawValue)")
    }

    /// Everything a paired Mac shows of this one: real products, their status, plans with each task's status and the
    /// running agent's last lines, open issues, and the actions it may run. Nothing about secrets, hosts, or folders.
    func remoteSnapshot(for mac: PairedMac) -> RemoteMacSnapshot {
        let reasons = waitReasons(board: agentBoard, reviews: reviews)
        let products = activeProducts.filter { !$0.isDemo }.map { product -> RemoteProduct in
            var shared = RemoteProduct.from(product)
            let badge = badge(product)
            shared.status = badge.label
            shared.tone = badge.tone
            shared.group = product.group
            shared.waiting = reasons[product.id].map { $0.map(\.title) }
            shared.issues = (product.issues ?? []).filter { !$0.isDone }.prefix(40).map {
                RemoteIssue(id: $0.id.uuidString, title: Redactor().redact($0.title), detail: $0.notes.isEmpty ? nil : Redactor().redact(String($0.notes.prefix(400))), addedAt: $0.createdAt)
            }
            shared.actions = product.recipes.filter { recipe in
                let production = product.environment(id: recipe.environmentID)?.tier.isProduction == true || recipe.safety == .productionCritical
                return recipe.isApproved && recipe.executor == .local && recipe.safety < .remoteWrite && !production
            }.map(\.label)
            let plans = product.plans ?? []
            let open = plans.filter { $0.phase != .done }
            let done = PlanHistory.done(plans).prefix(5)
            shared.plans = (open + done).map { plan in
                let next = plan.chosenSteps.first { !$0.isDone }?.id
                let running = runningTask(plan)
                let tail = running.map { TerminalLog.clean($0.session.text).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } } ?? []
                return RemotePlan.detailed(plan, status: { step in let s = taskStatus(step, in: plan, product: product, next: next); return (s.words, s.tone) },
                                           now: plan.phase == .executing ? planNowLine(plan) : nil, running: running != nil,
                                           waitingOnYou: running.flatMap { agentStates[$0.session.id]?.state.needsPerson } ?? false,
                                           tail: Array(tail.suffix(RemotePlan.maxTail)))
            }
            shared.terminals = remoteTerminals(product)
            shared.git = RemoteGit.from(product.primaryCheckout.flatMap { cache.git[$0.id] })
            return shared
        }
        return RemoteMacSnapshot(hostName: thisMacName, access: mac.level, products: products)
    }

    /// A product's terminals as the paired Mac sees them, newest first: agents with their last lines, shells by title only.
    func remoteTerminals(_ product: Product) -> [RemoteTerminal] {
        terminals.sessions(for: product.id).reversed().prefix(RemoteTerminal.maxPerProduct).map { session in
            let agent = agentProgram(in: session)
            return RemoteTerminal.shared(id: session.id, title: session.title, agent: agent, running: session.isRunning,
                                         waitingOnYou: agentStates[session.id]?.state.needsPerson ?? false, startedAt: session.startedAt,
                                         planID: taskRuns[session.id]?.planID, lines: agent == nil ? [] : TerminalLog.clean(session.text))
        }
    }

    func revokePairedMac(_ mac: PairedMac) {
        portfolio.settings.pairedMacs = remainingMacs(without: mac.id)
        save()
        record("remote.revoke", detail: "device=\(mac.name)")
        show("\(mac.name) can no longer send work to this Mac.")
    }

    /// One request from `forgedeck remote serve`. Pairing needs the code on screen; anything else needs a paired
    /// device's token and an allowed method.
    func handleRemoteEnvelope(_ params: [String: JSONValue]) -> IPCResponse {
        guard let raw = params["envelope"],
              let data = try? JSONCoding.encoder(pretty: false).encode(raw),
              let envelope = try? JSONCoding.decoder().decode(RemoteEnvelope.self, from: data) else {
            return .failure("The request is not a ForgeDeck remote request.")
        }
        if envelope.method == RemoteEnvelope.pairMethod { return pair(envelope) }
        guard let token = envelope.token, let mac = RemotePairing.authorize(device: envelope.device, token: token, paired: pairedMacs) else {
            record("remote.call", detail: "method=\(envelope.method)", outcome: "refused")
            return .failure("This Mac isn't paired with \(thisMacName), or it was revoked. Pair again in Settings › Remote Mac.")
        }
        if envelope.method == RemoteEnvelope.secretsMethod {
            guard mac.takesSecrets else {
                record("remote.call", detail: "device=\(mac.name) method=\(envelope.method)", outcome: "refused")
                return .failure("\(thisMacName) doesn't take secrets from this Mac. There, turn on Accept Secrets for it in Settings › Remote Mac.")
            }
        } else if !mac.level.allowed.contains(envelope.method) {
            record("remote.call", detail: "device=\(mac.name) method=\(envelope.method)", outcome: "refused")
            if let needed = RemoteAccess.needed(for: envelope.method) {
                return .failure("\(thisMacName) lets this Mac \(mac.level.title.lowercased()) only. To allow this, set it to \(needed.title) there, in Settings › Remote Mac.")
            }
            return .failure("A paired Mac can't ask for \(envelope.method).")
        }
        if let index = portfolio.settings.pairedMacs?.firstIndex(where: { $0.id == mac.id }) {
            portfolio.settings.pairedMacs?[index].lastSeen = .now
        }
        let p = envelope.params ?? [:]
        let response: IPCResponse
        switch envelope.method {
        case "remote.hello":
            response = .success("Connected to \(thisMacName).", data: .object(["hostName": .string(thisMacName)]))
        case "remote.products":
            let products = activeProducts.filter { !$0.isDemo }.map(RemoteProduct.from)
            response = .success(data: JSONValue.fromEncodable(products))
        case "remote.snapshot":
            response = .success(data: JSONValue.fromEncodable(remoteSnapshot(for: mac)))
        case "remote.issue.add":
            guard let product = p["product"]?.stringValue.flatMap({ portfolio.product(slug: $0) }), !product.isDemo else {
                response = .failure("No product \"\(p["product"]?.stringValue ?? "")\" on \(thisMacName).")
                break
            }
            guard let text = p["text"]?.stringValue, let issue = ProductIssues.make(from: text) else {
                response = .failure("Write the issue first.")
                break
            }
            update(product.id) { $0.issues = [issue] + ($0.issues ?? []) }
            record("issue.add", product: product, detail: "from=\(mac.name)")
            show("\(mac.name) added \u{201C}\(issue.title)\u{201D} to \(product.name)'s Issues.")
            response = .success("Added \u{201C}\(issue.title)\u{201D} to \(product.name) on \(thisMacName).")
        case "remote.plan.add":
            response = remotePlanAdd(p)
        case "remote.plan.new":
            response = terminals.quietly { remotePlanNew(p) }
        case "remote.prompt":
            // agent.start's own checks, with a title that says where the prompt came from.
            var forwarded = p
            forwarded["title"] = .string(p["title"]?.stringValue ?? "Prompt from \(mac.name)")
            response = dispatchIPC(IPCRequest(method: "agent.start", params: forwarded, source: "remote-mac"))
        case "remote.agent.send":
            // Only into the product's running agent, never a shell or another product's terminal.
            guard let product = p["product"]?.stringValue.flatMap({ portfolio.product(slug: $0) }), !product.isDemo else {
                response = .failure("No product \"\(p["product"]?.stringValue ?? "")\" on \(thisMacName).")
                break
            }
            let agents = terminals.sessions(for: product.id).filter { $0.isRunning && agentProgram(in: $0) != nil }
            let chosen: TerminalSession?
            if let wanted = p["terminal"]?.stringValue, !wanted.isEmpty {
                let shared = agents.map { RemoteTerminal(id: $0.id.uuidString, title: $0.title, agent: agentProgram(in: $0), running: true) }
                chosen = RemoteTerminal.find(wanted, in: shared).flatMap { found in agents.first { $0.id.uuidString == found.id } }
                guard chosen != nil else {
                    response = .failure("No running agent \(wanted) in \(product.name) on \(thisMacName). List them: \(Brand.cliName) remote terminals \(product.slug)")
                    break
                }
            } else {
                chosen = agents.last
            }
            guard let session = chosen else {
                response = .failure("No agent is running in \(product.name) on \(thisMacName). Start one: \(Brand.cliName) remote prompt \(product.slug) <text>")
                break
            }
            response = dispatchIPC(IPCRequest(method: "terminal.send", params: ["session": .string(session.id.uuidString), "text": p["text"] ?? .null],
                                              source: "remote-mac"))
        case RemoteEnvelope.secretsMethod:
            response = receiveSecrets(p, from: mac)
        case ProjectTransfer.beginMethod:
            response = beginTransfer(p, from: mac)
        case "remote.unpair":
            portfolio.settings.pairedMacs = remainingMacs(without: mac.id)
            show("\(mac.name) unpaired itself from this Mac.")
            response = .success("Unpaired from \(thisMacName).")
        default:
            // The command line's own handlers, with their checks: a demo product, a production action, or a secret is
            // refused there as it is from the command line.
            var forwarded = p
            if envelope.method == "plan.step.edit" { forwarded["byAgent"] = nil }
            response = dispatchIPC(IPCRequest(method: envelope.method, params: forwarded, source: "remote-mac"))
            if response.ok, let product = p["product"]?.stringValue.flatMap({ portfolio.product(slug: $0) }) {
                show("\(mac.name): \(response.message ?? envelope.method) (\(product.name))")
            }
        }
        save()
        record("remote.call", detail: "device=\(mac.name) method=\(envelope.method)", outcome: response.ok ? "ok" : "failed")
        return response
    }

    /// A plan written as JSON on the paired Mac, added ready to review here. Nothing is built until it is approved.
    private func remotePlanAdd(_ p: [String: JSONValue]) -> IPCResponse {
        guard let product = p["product"]?.stringValue.flatMap({ portfolio.product(slug: $0) }), !product.isDemo else {
            return .failure("No product \"\(p["product"]?.stringValue ?? "")\" on \(thisMacName).")
        }
        guard checkout(for: product) != nil else { return .failure("\(product.name) has no local folder on \(thisMacName).") }
        guard let text = p["plan"]?.stringValue, text.utf8.count <= 128 * 1024 else { return .failure("Send the plan as JSON, up to 128 KB.") }
        let agent = p["agent"]?.stringValue.flatMap { AgentCatalog.spec($0) != nil ? $0 : nil }
        switch PlanInbox.make(json: Data(text.utf8), brief: p["brief"]?.stringValue, agent: agent) {
        case .failure(let refusal):
            return .failure("The plan cannot be used yet: " + refusal.problems.joined(separator: " "))
        case .success(let plan):
            if let same = PlanInbox.repeated(plan, product: product, queued: []) {
                return .failure("\(product.name) already has a plan \u{201C}\(same.name)\u{201D} that is not done. Give this one another title.")
            }
            do { try PlanInbox.add(plan, to: product, location: store.location) } catch {
                return .failure("The plan could not be queued: \(error.localizedDescription)")
            }
            importPlanInbox()
            return .success("Added the plan \u{201C}\(plan.name)\u{201D} (\(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s")) to \(product.name) on \(thisMacName), ready to review. "
                            + "Approve it: \(Brand.cliName) remote plan approve \(product.slug) \(plan.id.uuidString.prefix(8))",
                            data: .object(["plan": .string(plan.id.uuidString)]))
        }
    }

    /// A goal from the paired Mac: an agent here reads the code and writes the plan, as Plan with Agent does.
    private func remotePlanNew(_ p: [String: JSONValue]) -> IPCResponse {
        guard let product = p["product"]?.stringValue.flatMap({ portfolio.product(slug: $0) }), !product.isDemo, !product.isArchived else {
            return .failure("No product \"\(p["product"]?.stringValue ?? "")\" on \(thisMacName).")
        }
        guard let checkout = checkout(for: product) else { return .failure("\(product.name) has no local folder on \(thisMacName).") }
        let goal = (p["goal"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, goal.count <= PlanWorkspace.maxBriefCharacters else { return .failure("Write the goal, up to 250,000 characters.") }
        let program = p["agent"]?.stringValue.flatMap { AgentCatalog.spec($0) != nil ? $0 : nil }
        guard let begun = beginPlan(goal, issue: nil, in: product) else { return .failure("The plan could not be started in \(product.name).") }
        // Unattended: approved as it is the moment it's written, and each task starts the next.
        let unattended = p["autoContinue"]?.boolValue == true
        let startWhenReady = p["start"]?.boolValue == true || unattended
        if startWhenReady {
            updatePlan(begun.id, in: product.id) { $0.startWhenReady = true; $0.autoContinue = unattended ? true : nil }
        }
        let plan = self.plan(begun.id, in: product.id) ?? begun
        let title = "Plan: " + (plan.name.count > 28 ? String(plan.name.prefix(27)) + "…" : plan.name)
        guard startSetupAgent(product, checkout: checkout, prompt: FeaturePlans.planPrompt(plan, issue: nil, product: product), title: title,
                              audit: "plan.start", program: program) != nil else {
            return .failure("Could not start the agent in \(product.name).")
        }
        let then = !startWhenReady ? "" : unattended ? "It starts once it's written and runs task after task unattended. "
            : "It starts once it's written; each later task waits for you. "
        return .success("\(AgentCatalog.name(program ?? portfolio.agentProgram(for: product))) is writing the plan in \(product.name) on \(thisMacName). "
                        + then + "Follow it: \(Brand.cliName) remote open \(product.slug)", data: .object(["plan": .string(plan.id.uuidString)]))
    }

    /// Secrets a paired Mac sent, written into this Mac's Keychain. Products are matched by slug; names only are kept
    /// in the audit log.
    private func receiveSecrets(_ p: [String: JSONValue], from mac: PairedMac) -> IPCResponse {
        guard let raw = p["items"], let data = try? JSONCoding.encoder(pretty: false).encode(raw),
              let items = try? JSONCoding.decoder().decode([KeyBundle.Item].self, from: data) else {
            return .failure("The secrets could not be read.")
        }
        let variables = items.filter { $0.variable != nil && $0.connection == nil && !$0.value.isEmpty }
        guard !variables.isEmpty, variables.count <= 500 else { return .failure("Send between 1 and 500 secrets.") }
        let plan = KeyBundle.plan(variables, into: portfolio, replace: p["replace"]?.boolValue ?? true) { keychain.exists($0.locator) }
        var outcome = RemoteSecretSync.Outcome()
        for (item, action) in plan {
            let name = item.variable?.key ?? "?"
            do {
                switch action {
                case .fill(let credential):
                    try keychain.write(item.value, locator: credential.locator)
                    outcome.stored.append(name)
                case .addVariable(let variable):
                    guard let locator = variable.credential?.locator else { continue }
                    try keychain.write(item.value, locator: locator)
                    portfolio.variables.append(variable)
                    outcome.stored.append(name)
                case .keep: outcome.kept.append(name)
                case .noPlace(let why): outcome.skipped.append("\(item.name) (\(why))")
                case .addConnection: outcome.skipped.append(item.name)
                }
            } catch {
                outcome.failed.append(name)
            }
        }
        save()
        record("remote.secrets.receive", detail: "device=\(mac.name) stored=\(outcome.stored.joined(separator: ",")) kept=\(outcome.kept.count) skipped=\(outcome.skipped.count) failed=\(outcome.failed.count)",
               outcome: outcome.failed.isEmpty ? "ok" : "partial")
        show("\(mac.name) sent \(outcome.stored.count) secret\(outcome.stored.count == 1 ? "" : "s") to this Mac's Keychain.")
        return .success(outcome.summary.replacingOccurrences(of: "Stored", with: "\(thisMacName) stored"), data: JSONValue.fromEncodable(outcome))
    }

    /// Lets a paired Mac send secrets into this Mac's Keychain, or stops it.
    func setAcceptsSecrets(_ on: Bool, for mac: PairedMac) {
        guard let index = portfolio.settings.pairedMacs?.firstIndex(where: { $0.id == mac.id }) else { return }
        portfolio.settings.pairedMacs?[index].acceptsSecrets = on ? true : nil
        save()
        record("remote.secrets.accept", detail: "device=\(mac.name) on=\(on)")
    }

    private func pair(_ envelope: RemoteEnvelope) -> IPCResponse {
        guard let request = envelope.pair, request.token.count >= 40 else { return .failure("The pairing request is incomplete.") }
        var code = pairingCode
        let check = RemotePairing.check(request.code, against: &code, now: .now)
        pairingCode = code
        let name = RemotePairing.cleanName(request.name)
        switch check {
        case .ok:
            var macs = pairedMacs.filter { $0.id != envelope.device }
            macs.append(PairedMac(id: envelope.device, name: name, tokenHash: RemotePairing.hash(request.token), access: pairingAccess))
            portfolio.settings.pairedMacs = macs
            save()
            record("remote.pair", detail: "device=\(name) access=\(pairingAccess.rawValue)")
            show("Paired with \(name): \(pairingAccess.title). Change or revoke it in Settings › Remote Mac.")
            return .success("Paired with \(thisMacName).", data: .object(["hostName": .string(thisMacName)]))
        case .noCode:
            record("remote.pair", detail: "device=\(name)", outcome: "refused")
            return .failure("No pairing code is showing on \(thisMacName). There, press Pair a Mac in Settings › Remote Mac, then type its code.")
        case .expired:
            record("remote.pair", detail: "device=\(name)", outcome: "refused")
            return .failure("That code expired. Show a new one on \(thisMacName).")
        case .wrong(let left):
            record("remote.pair", detail: "device=\(name) left=\(left)", outcome: "refused")
            return .failure(left > 0 ? "That code is wrong. \(left) tr\(left == 1 ? "y" : "ies") left." : "That code is wrong and no longer works. Show a new one on \(thisMacName).")
        }
    }

    // MARK: Setup, from Settings

    /// The host's side: Remote Login, the host key fingerprint, and the command line.
    func checkHostSetup() async {
        if Runtime.isAutomated { return }
        remoteSetup.remoteLoginOn = await RemoteMacSetup.remoteLoginIsOn()
        remoteSetup.hostFingerprint = await RemoteMacSetup.hostFingerprint()
    }

    /// The sending Mac's side: a key, the other Mac's host key, and a connection without a password.
    func checkSendSetup(alias: String) async {
        if Runtime.isAutomated { return }
        remoteSetup.publicKey = RemoteMacSetup.publicKey()
        remoteSetup.keyChecked = true
        let alias = alias.trimmingCharacters(in: .whitespaces)
        guard SSHConfig.isValidAlias(alias) else {
            remoteSetup.hostKeyKnown = nil; remoteSetup.connects = nil; remoteSetup.connectProblem = nil
            return
        }
        remoteSetup.checking = true
        defer { remoteSetup.checking = false }
        let inspector = SSHInspector(timeout: 10)
        remoteSetup.hostKeyKnown = await inspector.hostKeyIsKnown(alias: alias)
        guard let uptime = SSHProbeCommand.find("uptime") else { return }
        let result = await inspector.probe(alias: alias, command: uptime)
        remoteSetup.connects = result.ok
        remoteSetup.connectProblem = result.ok ? nil : result.detail
    }

    func openSharingSettings() {
        guard let url = URL(string: RemoteMacSetup.sharingSettingsURL) else { return }
        NSWorkspace.shared.open(url)
        record("remote.setup.sharing")
    }

    /// Makes an SSH key in ForgeDeck's terminal, where ssh-keygen asks for a passphrase.
    func createSSHKey(alias: String) {
        runSetupStep(RemoteMacSetup.createKeyCommand(comment: thisMacName), title: "Create SSH Key", alias: alias)
        record("remote.setup.key")
    }

    /// Installs this Mac's key on the other Mac in ForgeDeck's terminal: compare and accept its host key there, then
    /// type its password once.
    func installSSHKey(alias: String) {
        guard let key = RemoteMacSetup.publicKey() else { return show("Create an SSH key first.", isError: true) }
        guard let command = RemoteMacSetup.installKeyCommand(publicKey: key, alias: alias.trimmingCharacters(in: .whitespaces)) else {
            return show("Type the other Mac's SSH host, such as mini.local.", isError: true)
        }
        runSetupStep(command, title: "Connect to \(alias)", alias: alias)
        record("remote.setup.connect", detail: "host=\(alias)")
        show("In the terminal: check that the fingerprint matches the one in the other Mac's Settings › Remote Mac, type yes, then its password.")
    }

    private func runSetupStep(_ command: [String], title: String, alias: String) {
        guard let launch = TerminalLaunch.command(command, kind: .command, title: title, in: NSHomeDirectory()) else { return }
        let session = terminals.open(launch, productID: nil, checkoutID: nil)
        session.onExit = { [weak self] _ in Task { await self?.checkSendSetup(alias: alias) } }
        terminals.select(session)
        terminals.isVisible = true
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeMain { window.makeKeyAndOrderFront(nil) }
    }

    // MARK: Sending Mac: the host link

    var remoteHost: RemoteHostLink? { portfolio.settings.remoteHost }

    /// Pairs this Mac with a host: makes a token, sends it with the code over SSH, and keeps it in the Keychain.
    func pairRemote(alias: String, code: String) async {
        let alias = alias.trimmingCharacters(in: .whitespaces)
        guard SSHConfig.isValidAlias(alias) else { return show("Type the other Mac's SSH host, such as mini.local.", isError: true) }
        guard RemotePairing.normalize(code).count == RemotePairing.length else {
            return show("The code has \(RemotePairing.length) letters and digits, as shown on the other Mac.", isError: true)
        }
        remoteBusy = true
        defer { remoteBusy = false }
        let device = UUID()
        let token = RemotePairing.makeToken()
        let envelope = RemoteEnvelope(device: device, token: nil, method: RemoteEnvelope.pairMethod,
                                      pair: .init(code: RemotePairing.normalize(code), name: thisMacName, token: token))
        let response = await remoteClient.call(alias: alias, envelope)
        guard response.ok else {
            record("remote.link", detail: "host=\(alias)", outcome: "failed")
            return show(response.error ?? "Pairing failed.", isError: true)
        }
        let hostName = response.data?["hostName"]?.stringValue ?? alias
        let link = RemoteHostLink(alias: alias, deviceID: device, hostName: hostName)
        do { try keychain.write(token, locator: link.tokenLocator) } catch {
            return show("Paired, but the Keychain refused the token: \(error.localizedDescription). Revoke this Mac on \(hostName) and try again.", isError: true)
        }
        if let old = remoteHost, old.deviceID != device { try? keychain.delete(old.tokenLocator) }
        portfolio.settings.remoteHost = link
        save()
        record("remote.link", detail: "host=\(alias)")
        show("Paired with \(hostName). Issue Notes and Remote Plans can send work there.")
        await refreshRemote()
    }

    /// Forgets the host here and asks it to forget this Mac.
    func unpairRemote() async {
        guard let link = remoteHost else { return }
        let response = await remoteCall("remote.unpair")
        try? keychain.delete(link.tokenLocator)
        portfolio.settings.remoteHost = nil
        remoteProducts = []
        remoteSnapshot = nil
        if case .remote = route { route = .overview }
        notesRemoteSlug = nil
        save()
        record("remote.unlink", detail: "host=\(link.alias)")
        show(response.ok ? "Unpaired from \(link.hostName)." : "Unpaired here. \(link.hostName) didn't answer; revoke this Mac there in Settings › Remote Mac.")
    }

    /// Brings the main window forward with Remote Plans open.
    func showRemotePlans() {
        sheet = .remotePlans
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeMain { window.makeKeyAndOrderFront(nil) }
    }

    /// One call to the host with this Mac's token.
    func remoteCall(_ method: String, _ params: [String: JSONValue]? = nil) async -> IPCResponse {
        guard let link = remoteHost else { return .failure("No remote Mac is paired. Pair one in Settings › Remote Mac.") }
        guard let token = try? keychain.read(link.tokenLocator) else {
            return .failure("This Mac's token for \(link.hostName) is missing from the Keychain. Pair again.")
        }
        return await remoteClient.call(alias: link.alias, RemoteEnvelope(device: link.deviceID, token: token, method: method, params: params))
    }

    /// What the host lets this Mac do, as of its last answer.
    var remoteAccess: RemoteAccess { remoteSnapshot?.access ?? .addWork }

    func remoteProduct(_ slug: String) -> RemoteProduct? { remoteSnapshot?.products.first { $0.slug == slug } }

    /// Reads everything the host shares: products, plans with each task's status, running agents' last lines, issues.
    /// An older host that has no snapshot answers with its products and open plans.
    func refreshRemote() async {
        guard remoteHost != nil, !Runtime.isSnapshot else { return }
        remoteBusy = true
        defer { remoteBusy = false }
        let full = await remoteCall("remote.snapshot")
        if full.ok, let data = full.data, let encoded = try? JSONCoding.encoder(pretty: false).encode(data),
           let snapshot = try? JSONCoding.decoder().decode(RemoteMacSnapshot.self, from: encoded) {
            remoteSnapshot = snapshot
            remoteProducts = snapshot.products
            remoteProblem = nil
            remoteCheckedAt = .now
            Task { await compareWithRemote() }
            return
        }
        let response = await remoteCall("remote.products")
        guard response.ok, let data = response.data,
              let encoded = try? JSONCoding.encoder(pretty: false).encode(data),
              let products = try? JSONCoding.decoder().decode([RemoteProduct].self, from: encoded) else {
            remoteProblem = response.error ?? "The remote Mac's answer could not be read."
            return
        }
        remoteProducts = products
        remoteProblem = nil
        remoteCheckedAt = .now
        Task { await compareWithRemote() }
    }

    /// Compares each paired-Mac product with this Mac's checkout of it. Git runs only when either side's commit, branch,
    /// or uncommitted count changed; a host commit this Mac lacks is fetched once.
    func compareWithRemote() async {
        guard !remoteComparing else { return }
        remoteComparing = true
        defer { remoteComparing = false }
        var next: [String: MachineComparison] = [:]
        for product in remoteProducts {
            guard let there = product.git,
                  let counterpart = MachineCompare.counterpart(for: product, portfolio: portfolio, cache: cache) else { continue }
            let here = cache.git[counterpart.checkout.id]
            if let known = remoteComparisons[product.slug], known.key == MachineCompare.key(here: here, there: there, counterpart: counterpart) {
                next[product.slug] = known
                continue
            }
            let fetchKey = "\(counterpart.checkout.id)|\(there.sha ?? "")"
            let result = await MachineCompare.compare(counterpart, here: here, there: there, git: engine.git,
                                                      fetch: !remoteFetchedFor.contains(fetchKey))
            if result.fetched { remoteFetchedFor.insert(fetchKey) }
            next[product.slug] = result
        }
        remoteComparisons = next
    }

    /// This Mac's product for a paired-Mac product, when one matches.
    func localCounterpart(_ remote: RemoteProduct) -> Product? {
        (remoteComparisons[remote.slug]?.counterpart.productID).flatMap { product($0) }
    }

    /// Fetches this Mac's checkout of a paired-Mac product, reads it again, and compares again.
    func fetchForRemote(_ remote: RemoteProduct) {
        guard let counterpart = remoteComparisons[remote.slug]?.counterpart
                ?? MachineCompare.counterpart(for: remote, portfolio: portfolio, cache: cache),
              let local = product(counterpart.productID) else {
            return show("\(remote.name) has no checkout on this Mac.", isError: true)
        }
        Task {
            show("Fetching \(counterpart.checkout.name)…")
            let result = await engine.git.fetch(path: counterpart.checkout.path)
            guard result?.ok == true else {
                return show("Fetch failed: \(Redactor().redact(result?.stderr.split(separator: "\n").first.map(String.init) ?? "git could not run"))", isError: true)
            }
            await refresh(local, announce: false)
            remoteComparisons[remote.slug] = nil
            await compareWithRemote()
            let host = remoteHost?.hostName ?? "the remote Mac"
            show(remoteComparisons[remote.slug].map { "Fetched \(counterpart.checkout.name). \($0.headline(host: host))" } ?? "Fetched \(counterpart.checkout.name)")
        }
    }

    @discardableResult
    func addRemoteIssue(_ text: String, slug: String) async -> Bool {
        guard let title = ProductIssues.make(from: text)?.title else { return false }
        let response = await remoteCall("remote.issue.add", ["product": .string(slug), "text": .string(text)])
        guard response.ok else { show(response.error ?? "The remote Mac didn't add it.", isError: true); return false }
        remoteNotes.insert(RemoteNoteEntry(slug: slug, title: title, at: .now), at: 0)
        record("remote.issue.add", detail: "product=\(slug)")
        return true
    }

    @discardableResult
    func addRemoteStep(_ title: String, detail: String, plan: RemotePlan, slug: String) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        var params: [String: JSONValue] = ["product": .string(slug), "plan": .string(plan.id.uuidString), "title": .string(title)]
        if !detail.isEmpty { params["detail"] = .string(detail) }
        let response = await remoteCall("plan.step.add", params)
        guard response.ok else { show(response.error ?? "The remote Mac didn't add the step.", isError: true); return false }
        record("remote.plan.step.add", detail: "product=\(slug)")
        show(response.message ?? "Added the step.")
        await refreshRemote()
        return true
    }

    /// One action on the host: the result as a toast, then a fresh read so the page shows the change.
    @discardableResult
    func remoteAct(_ method: String, _ params: [String: JSONValue], key: String) async -> Bool {
        guard !remoteActing.contains(key) else { return false }
        remoteActing.insert(key)
        defer { remoteActing.remove(key) }
        let response = await remoteCall(method, params)
        record("remote.act", detail: "method=\(method) product=\(params["product"]?.stringValue ?? "")", outcome: response.ok ? "ok" : "failed")
        if response.ok { show(response.message ?? "Done on \(remoteHost?.hostName ?? "the remote Mac").") }
        else { show(response.error ?? "The remote Mac didn't do it.", isError: true) }
        await refreshRemote()
        return response.ok
    }

    /// Asks before sending this Mac's Keychain secrets to the paired host: every product's, or the products named.
    func confirmSendSecrets(products: [String]? = nil) {
        guard let link = remoteHost else { return show("Pair a remote Mac first in Settings › Remote Mac.", isError: true) }
        let chosen = RemoteSecretSync.select(portfolio, products: products)
        guard !chosen.isEmpty else { return show("There are no Keychain secrets to send.") }
        let names = Array(Set(chosen.map(\.key))).sorted()
        sheet = .confirm(ConfirmRequest(
            title: "Send \(chosen.count) Secret\(chosen.count == 1 ? "" : "s") to \(link.hostName)",
            message: "Each value goes into \(link.hostName)'s Keychain over SSH, for the same products there, so plans on it can use them. "
                + "A product it doesn't have is skipped. \(link.hostName) must accept secrets from this Mac in its Settings › Remote Mac.",
            checks: [.init(label: "To", meta: "\(link.hostName) (\(link.alias))", ok: true),
                     .init(label: "Secrets", meta: names.count > 12 ? names.prefix(12).joined(separator: ", ") + ", and \(names.count - 12) more" : names.joined(separator: ", "), ok: true)],
            footnote: "Asks for Touch ID. Values replace the ones there. Names only go in the audit log, here and there.",
            confirmLabel: "Hold to Send",
            requiresHold: true,
            action: { [weak self] in Task { await self?.sendSecrets(chosen) } }))
    }

    /// Reads each value after Touch ID and sends them in one request. Returns the host's summary, or nil on failure.
    @discardableResult
    func sendSecrets(_ chosen: [VariableDefinition], replace: Bool = true) async -> String? {
        guard let link = remoteHost else { return nil }
        if !Runtime.isAutomated {
            guard await DeviceOwnerAuthorizer().confirm(reason: "send \(chosen.count) secrets to \(link.hostName)") else {
                record("remote.secrets.push", detail: "host=\(link.alias) count=\(chosen.count)", outcome: "denied")
                show("Authentication was cancelled. Nothing was sent.")
                return nil
            }
        }
        var items: [KeyBundle.Item] = []
        var unreadable: [String] = []
        for variable in chosen {
            guard let credential = variable.credential, let value = try? await credentials.value(for: credential) else {
                unreadable.append(variable.key)
                continue
            }
            items.append(KeyBundle.item(variable, value: value, in: portfolio))
        }
        guard !items.isEmpty else { show("The Keychain would not read any of them.", isError: true); return nil }
        remoteBusy = true
        defer { remoteBusy = false }
        let response = await remoteCall(RemoteEnvelope.secretsMethod, ["items": JSONValue.fromEncodable(items), "replace": .bool(replace)])
        record("remote.secrets.push", detail: "host=\(link.alias) names=\(items.compactMap(\.variable?.key).joined(separator: ","))", outcome: response.ok ? "ok" : "failed")
        guard response.ok else { show(response.error ?? "\(link.hostName) didn't take them.", isError: true); return nil }
        let message = (response.message ?? "Sent.") + (unreadable.isEmpty ? "" : " Left out \(unreadable.count) the Keychain wouldn't read: \(unreadable.joined(separator: ", ")).")
        show(message)
        return message
    }

    /// Opens a remote product's page, reading the host first when nothing is loaded yet.
    func openRemote(_ slug: String) {
        go(.remote(slug))
        if remoteSnapshot == nil { Task { await refreshRemote() } }
    }
}
