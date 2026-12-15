import Foundation

// `forgedeck remote …` on the Mac you send work from: everything goes to the paired Mac over SSH with this Mac's token,
// and the host checks the pairing and what this Mac may do. Nothing here needs ForgeDeck open on this Mac: the CLI
// reads the host link from portfolio.json and the token from the Keychain.

extension CLI {
    static let remoteUsage = """
    usage: \(Brand.cliName) remote <command>   (the Mac you offload work to, paired in Settings › Remote Mac)
      status                                   the host, and what it lets this Mac do
      list [--json]                            its products, with status and plans
      open <product> [--json]                  one product: status, plans and their tasks, terminals, the running agent's last lines, issues
      terminals <product> [--lines <n>] [--json]   its terminals there: agents with their last lines, shells by title
      issue <product> <text | ->               add an issue
      plan add <product> <file | -> [--brief <text>] [--agent <name>]   add a plan written as JSON, ready to review there
      plan new <product> <goal | -> [--agent <name>] [--start | --unattended]   an agent there reads the code and writes the plan;
                                               --start approves and starts it once written, --unattended also runs every task after it
      plan approve|start|pause|resume|restart <product> [<plan>] [--auto-continue] [--agent <name>]
      prompt <product> <text | -> [--agent <name>] [--model <id>] [--title <text>]   start an agent there with this prompt
      send <product> <text | -> [--terminal <id>]   type into the product's running agent there, or the one with this id
      reply <product> <answer>                 answer the agent that is waiting on a question
      secrets push [<product>…] [--keep]       send secrets to the host's Keychain (Touch ID; the host must accept them)
      transfer <product> [--include-env] [--json]   copy a product here (its code folders and record) to the paired Mac
      serve                                    run by a paired Mac over SSH, with the request on stdin
      receive                                  run by a paired Mac over SSH, with one part of a transferred project on stdin
    """

    func remoteMac(_ args: Arguments) async -> Int32 {
        var rest = args.positional
        guard !rest.isEmpty else { io.err(Self.remoteUsage); return CLIExit.usage }
        let sub = rest.removeFirst()
        let asJSON = args.switches.contains("json")
        switch sub {
        case "serve": return remoteServe()
        case "receive": return await remoteReceive()
        case "transfer":
            guard let slug = rest.first else { io.err("usage: \(Brand.cliName) remote transfer <product> [--include-env] [--json]"); return CLIExit.usage }
            return await remoteTransfer(slug, includeEnv: args.switches.contains("include-env"), asJSON: asJSON)
        case "status":
            guard let snapshot = await remoteSnapshot() else { return CLIExit.failure }
            if asJSON { io.out(json(snapshot)); return CLIExit.ok }
            io.out("Connected to \(snapshot.hostName). It lets this Mac: \(snapshot.access.title). \(snapshot.access.summary)")
            io.out("\(snapshot.products.count) product\(snapshot.products.count == 1 ? "" : "s"). See them: \(Brand.cliName) remote list")
            return CLIExit.ok
        case "list":
            guard let snapshot = await remoteSnapshot() else { return CLIExit.failure }
            if asJSON { io.out(json(snapshot.products)); return CLIExit.ok }
            for product in snapshot.products {
                let open = product.plans.filter { $0.phase != "done" }
                let plans = open.isEmpty ? "no open plans" : "\(open.count) open plan\(open.count == 1 ? "" : "s")"
                io.out("\(product.slug.padding(toLength: 22, withPad: " ", startingAt: 0))  \(product.name) · \(product.status ?? "?") · \(plans) · \(product.openIssues) open issue\(product.openIssues == 1 ? "" : "s")")
            }
            return CLIExit.ok
        case "open", "show":
            guard let query = rest.first else { io.err("usage: \(Brand.cliName) remote open <product> [--json]"); return CLIExit.usage }
            guard let snapshot = await remoteSnapshot() else { return CLIExit.failure }
            guard let product = Self.remoteProduct(query, in: snapshot) else {
                io.err("error: \(snapshot.hostName) has no product \"\(query)\". See \(Brand.cliName) remote list.")
                return CLIExit.failure
            }
            if asJSON { io.out(json(product)); return CLIExit.ok }
            printRemote(product, host: snapshot.hostName)
            return CLIExit.ok
        case "terminals":
            guard let query = rest.first else { io.err("usage: \(Brand.cliName) remote terminals <product> [--lines <n>] [--json]"); return CLIExit.usage }
            guard let snapshot = await remoteSnapshot() else { return CLIExit.failure }
            guard let product = Self.remoteProduct(query, in: snapshot) else {
                io.err("error: \(snapshot.hostName) has no product \"\(query)\". See \(Brand.cliName) remote list.")
                return CLIExit.failure
            }
            guard let terminals = product.terminals else {
                io.err("error: \(snapshot.hostName) doesn't list terminals yet. Update \(Brand.name) there.")
                return CLIExit.failure
            }
            if asJSON { io.out(json(terminals)); return CLIExit.ok }
            if terminals.isEmpty { io.out("No terminals in \(product.name) on \(snapshot.hostName).") }
            printTerminals(terminals, lines: args.flags["lines"].flatMap(Int.init) ?? RemoteTerminal.maxTail)
            return CLIExit.ok
        case "issue":
            guard rest.count >= 2, let text = remoteText(Array(rest.dropFirst())) else {
                io.err("usage: \(Brand.cliName) remote issue <product> <text | ->"); return CLIExit.usage
            }
            return await remoteRun("remote.issue.add", ["product": .string(rest[0]), "text": .string(text)], asJSON: asJSON)
        case "plan": return await remotePlan(rest, args: args, asJSON: asJSON)
        case "prompt":
            guard rest.count >= 2, let text = remoteText(Array(rest.dropFirst())) else {
                io.err("usage: \(Brand.cliName) remote prompt <product> <text | -> [--agent <name>] [--model <id>] [--title <text>]"); return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(rest[0]), "prompt": .string(text)]
            for (flag, key) in [("agent", "agent"), ("model", "model"), ("title", "title")] { if let value = args.flags[flag] { params[key] = .string(value) } }
            return await remoteRun("remote.prompt", params, asJSON: asJSON)
        case "send":
            guard rest.count >= 2, let text = remoteText(Array(rest.dropFirst())) else {
                io.err("usage: \(Brand.cliName) remote send <product> <text | ->"); return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(rest[0]), "text": .string(text)]
            if let terminal = args.flags["terminal"] { params["terminal"] = .string(terminal) }
            return await remoteRun("remote.agent.send", params, asJSON: asJSON)
        case "reply":
            guard rest.count >= 2 else { io.err("usage: \(Brand.cliName) remote reply <product> <answer>"); return CLIExit.usage }
            return await remoteRun("terminal.reply", ["product": .string(rest[0]), "answer": .string(rest.dropFirst().joined(separator: " "))], asJSON: asJSON)
        case "secrets":
            guard rest.first == "push" else { io.err("usage: \(Brand.cliName) remote secrets push [<product>…] [--keep]"); return CLIExit.usage }
            return await remoteSecretsPush(Array(rest.dropFirst()), keep: args.switches.contains("keep"), asJSON: asJSON)
        default:
            io.err(Self.remoteUsage)
            return CLIExit.usage
        }
    }

    /// `forgedeck remote serve`: the end of a Remote Mac call on the host. Another Mac runs it over SSH with one
    /// request on stdin; the running app checks the pairing. Prints one JSON response.
    private func remoteServe() -> Int32 {
        let input = FileHandle.standardInput.readData(ofLength: RemoteEnvelope.maxBytes + 1)
        let response = RemoteServe.handle(input) { request in
            RemoteIPC.call(request, location: store.location, timeoutSeconds: 15)
        }
        io.out(json(response))
        return response.ok ? CLIExit.ok : CLIExit.failure
    }

    /// `forgedeck remote receive`: one part of a project another Mac transfers here, on stdin. The running app checks
    /// the pairing and the ticket and says where the part goes; this keeps exactly the bytes announced.
    private func remoteReceive() async -> Int32 {
        let location = store.location
        let response = await ProjectTransfer.receive(FileHandle.standardInput, runner: SystemProcessRunner()) { request in
            RemoteIPC.call(request, location: location, timeoutSeconds: 60)
        }
        io.out(json(response))
        return response.ok ? CLIExit.ok : CLIExit.failure
    }

    /// `forgedeck remote transfer <product>`: packs the product's code folders here and sends them, with its record,
    /// to the paired Mac. This Mac's copy is not changed.
    private func remoteTransfer(_ query: String, includeEnv: Bool, asJSON: Bool) async -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        guard let link = portfolio.settings.remoteHost else {
            io.err("error: no remote Mac is paired. Pair one in \(Brand.name) › Settings › Remote Mac.")
            return CLIExit.failure
        }
        guard let product = portfolio.product(slug: query) ?? portfolio.products.first(where: { $0.name.lowercased() == query.lowercased() }) else {
            io.err("error: no product \"\(query)\" here. See \(Brand.cliName) list.")
            return CLIExit.failure
        }
        guard let token = try? exec.credentials.keychain.read(link.tokenLocator) else {
            io.err("error: this Mac's token for \(link.hostName) is missing from the Keychain. Pair again in Settings › Remote Mac.")
            return CLIExit.failure
        }
        let prepared: ProjectTransfer.Prepared
        do { prepared = try ProjectTransfer.prepare(product, includeEnv: includeEnv) } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
        let size = ByteCountFormatter.string(fromByteCount: prepared.bytes, countStyle: .file)
        io.err("Transferring \(product.name) to \(link.hostName): \(prepared.folders.count) folder\(prepared.folders.count == 1 ? "" : "s"), \(prepared.files) files, \(size).")
        if prepared.skippedFolders > 0 { io.err("Leaving out \(prepared.skippedFolders) folder\(prepared.skippedFolders == 1 ? "" : "s") a build makes again (node_modules, .build, …).") }
        if !prepared.skippedEnvFiles.isEmpty {
            io.err("Leaving out .env files: \(prepared.skippedEnvFiles.joined(separator: ", ")). Send secrets with \(Brand.cliName) remote secrets push \(product.slug), or pass --include-env.")
        }
        for (name, why) in prepared.leftOut { io.err("Leaving out \(name): \(why).") }
        let err = io.err
        let response = await ProjectTransfer.Sender(runner: remoteClient.runner, client: remoteClient)
            .send(prepared, to: link, token: token, from: Host.current().localizedName ?? "another Mac") { line in err(line) }
        exec.audit.record(AuditEvent(actor: "cli", action: "remote.transfer", product: product.slug,
                                     detail: "host=\(link.alias) folders=\(prepared.folders.count) files=\(prepared.files) env=\(includeEnv)",
                                     outcome: response.ok ? "ok" : "failed"))
        if asJSON { io.out(json(response)); return response.ok ? CLIExit.ok : CLIExit.failure }
        guard response.ok else { io.err("error: \(response.error ?? "\(link.hostName) refused it.")"); return CLIExit.failure }
        io.out(response.message ?? "Transferred.")
        return CLIExit.ok
    }

    private func remotePlan(_ rest: [String], args: Arguments, asJSON: Bool) async -> Int32 {
        guard rest.count >= 2 else { io.err(Self.remoteUsage); return CLIExit.usage }
        let action = rest[0], slug = rest[1]
        var params: [String: JSONValue] = ["product": .string(slug)]
        if let agent = args.flags["agent"] {
            guard AgentCatalog.spec(agent) != nil else {
                io.err("error: --agent is one of \(AgentCatalog.all.map(\.program).joined(separator: ", ")).")
                return CLIExit.usage
            }
            params["agent"] = .string(agent)
        }
        switch action {
        case "add":
            guard let source = rest.dropFirst(2).first else {
                io.err("usage: \(Brand.cliName) remote plan add <product> <file | -> [--brief <text>] [--agent <name>]"); return CLIExit.usage
            }
            let data = source == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: source)))
            guard let data, data.count <= 128 * 1024, let text = String(data: data, encoding: .utf8) else {
                io.err("error: could not read \(source), or it is over 128 KB."); return CLIExit.failure
            }
            // Checked here first, so a mistake is named before anything is sent.
            if case .failure(let refusal) = PlanInbox.make(json: data, brief: args.flags["brief"], agent: args.flags["agent"]) {
                io.err("The plan cannot be used yet. Fix these and run it again:")
                for problem in refusal.problems { io.err("- " + problem) }
                return CLIExit.failure
            }
            params["plan"] = .string(text)
            if let brief = args.flags["brief"] { params["brief"] = .string(brief) }
            return await remoteRun("remote.plan.add", params, asJSON: asJSON)
        case "new":
            guard let goal = remoteText(Array(rest.dropFirst(2))) else {
                io.err("usage: \(Brand.cliName) remote plan new <product> <goal | -> [--agent <name>] [--start | --unattended]"); return CLIExit.usage
            }
            params["goal"] = .string(goal)
            if args.switches.contains("unattended") { params["start"] = .bool(true); params["autoContinue"] = .bool(true) }
            else if args.switches.contains("start") { params["start"] = .bool(true) }
            return await remoteRun("remote.plan.new", params, asJSON: asJSON)
        case "approve", "start", "pause", "resume", "restart":
            if let plan = rest.dropFirst(2).first { params["plan"] = .string(plan) }
            if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(true) }
            return await remoteRun("plan.\(action)", params, asJSON: asJSON)
        default:
            io.err(Self.remoteUsage)
            return CLIExit.usage
        }
    }

    /// Text from the arguments, or stdin for "-". nil when empty.
    private func remoteText(_ words: [String]) -> String? {
        let text = words == ["-"] ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : words.joined(separator: " ")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func remoteProduct(_ query: String, in snapshot: RemoteMacSnapshot) -> RemoteProduct? {
        let lower = query.lowercased()
        return snapshot.products.first { $0.slug == lower } ?? snapshot.products.first { $0.name.lowercased() == lower }
            ?? {
                let matches = snapshot.products.filter { $0.name.lowercased().contains(lower) || $0.slug.contains(lower) }
                return matches.count == 1 ? matches[0] : nil
            }()
    }

    private func printRemote(_ product: RemoteProduct, host: String) {
        io.out("\(product.name) (\(product.slug)) on \(host) · \(product.status ?? "status unknown")")
        if let waiting = product.waiting, !waiting.isEmpty { io.out("Waiting on you: " + waiting.joined(separator: "; ")) }
        if product.plans.isEmpty { io.out("No plans.") }
        for plan in product.plans {
            let (done, total) = plan.progress
            let flags = [plan.running == true ? "agent working" : nil, plan.waitingOnYou == true ? "waiting on you" : nil,
                         plan.autoContinue == true ? "auto-continue" : nil,
                         plan.startWhenReady == true ? "starts when written" : nil].compactMap { $0 }
            io.out("")
            io.out("Plan \(plan.id.uuidString.prefix(8))  \(plan.name)  [\(plan.phase), \(done) of \(total)\(flags.isEmpty ? "" : ", " + flags.joined(separator: ", "))]")
            if let now = plan.now { io.out("  now: \(now)") }
            for step in plan.steps { io.out("  \(step.done ? "✓" : "·") \(step.id)  \(step.title)\(step.status.map { "  (\($0))" } ?? "")") }
            if let tail = plan.tail, !tail.isEmpty {
                io.out("  last lines:")
                for line in tail { io.out("    " + line) }
            }
        }
        if let terminals = product.terminals, !terminals.isEmpty {
            io.out("")
            io.out("Terminals (see their last lines: \(Brand.cliName) remote terminals \(product.slug)):")
            printTerminals(terminals, lines: 0)
        }
        if let issues = product.issues, !issues.isEmpty {
            io.out("")
            io.out("Open issues:")
            for issue in issues { io.out("  \(issue.id.prefix(8))  \(issue.title)") }
        }
        if let actions = product.actions, !actions.isEmpty { io.out(""); io.out("Actions it may run: " + actions.joined(separator: ", ")) }
    }

    private func printTerminals(_ terminals: [RemoteTerminal], lines: Int) {
        for terminal in terminals {
            let state = [terminal.running ? "running" : "ended", terminal.waitingOnYou == true ? "waiting on you" : nil].compactMap { $0 }
            let kind = terminal.agent.map { AgentCatalog.name($0) } ?? "shell"
            io.out("  \(terminal.id.prefix(8).lowercased())  \(terminal.title)  [\(kind), \(state.joined(separator: ", "))]")
            if lines > 0, let tail = terminal.tail, !tail.isEmpty {
                for line in tail.suffix(lines) { io.out("      " + line) }
            }
        }
    }

    // MARK: The call

    /// One call to the paired host with this Mac's token. Prints the problem and returns nil when it can't be made.
    func remoteCall(_ method: String, _ params: [String: JSONValue]? = nil) async -> IPCResponse? {
        guard let portfolio = loadPortfolio() else { return nil }
        guard let link = portfolio.settings.remoteHost else {
            io.err("error: no remote Mac is paired. Pair one in \(Brand.name) › Settings › Remote Mac.")
            return nil
        }
        guard let token = try? exec.credentials.keychain.read(link.tokenLocator) else {
            io.err("error: this Mac's token for \(link.hostName) is missing from the Keychain. Pair again in Settings › Remote Mac.")
            return nil
        }
        let response = await remoteClient.call(alias: link.alias, RemoteEnvelope(device: link.deviceID, token: token, method: method, params: params))
        exec.audit.record(AuditEvent(actor: "cli", action: "remote.act", product: params?["product"]?.stringValue,
                                     detail: "method=\(method) host=\(link.alias)", outcome: response.ok ? "ok" : "failed"))
        return response
    }

    private func remoteRun(_ method: String, _ params: [String: JSONValue], asJSON: Bool) async -> Int32 {
        guard let response = await remoteCall(method, params) else { return CLIExit.failure }
        if asJSON { io.out(json(response)); return response.ok ? CLIExit.ok : CLIExit.failure }
        if response.ok {
            io.out(response.message ?? "Done.")
            return CLIExit.ok
        }
        io.err("error: \(response.error ?? "the remote Mac refused it.")")
        return CLIExit.failure
    }

    private func remoteSnapshot() async -> RemoteMacSnapshot? {
        guard let response = await remoteCall("remote.snapshot") else { return nil }
        guard response.ok, let data = response.data, let encoded = try? JSONCoding.encoder(pretty: false).encode(data),
              let snapshot = try? JSONCoding.decoder().decode(RemoteMacSnapshot.self, from: encoded) else {
            io.err("error: \(response.error ?? "the remote Mac's answer could not be read.")")
            return nil
        }
        return snapshot
    }

    // MARK: Secrets

    /// Reads the chosen Keychain secrets after Touch ID and sends them to the host in one request body over SSH.
    /// Values never reach an argument list, the output, or the audit log here.
    private func remoteSecretsPush(_ slugs: [String], keep: Bool, asJSON: Bool) async -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        guard let link = portfolio.settings.remoteHost else {
            io.err("error: no remote Mac is paired. Pair one in \(Brand.name) › Settings › Remote Mac.")
            return CLIExit.failure
        }
        for slug in slugs where portfolio.product(slug: slug) == nil {
            io.err("error: no product \"\(slug)\" here. See \(Brand.cliName) list.")
            return CLIExit.failure
        }
        let chosen = RemoteSecretSync.select(portfolio, products: slugs)
        guard !chosen.isEmpty else {
            io.err("No Keychain secrets to send\(slugs.isEmpty ? "" : " for " + slugs.joined(separator: ", ")).")
            return CLIExit.failure
        }
        guard await exec.authorizer.confirm(reason: "send \(chosen.count) secret\(chosen.count == 1 ? "" : "s") to \(link.hostName)") else {
            exec.audit.record(AuditEvent(actor: "cli", action: "remote.secrets.push", detail: "host=\(link.alias) count=\(chosen.count)", outcome: "denied"))
            io.err("Authentication was cancelled. Nothing was sent.")
            return CLIExit.denied
        }
        var items: [KeyBundle.Item] = []
        var unreadable: [String] = []
        for variable in chosen {
            guard let credential = variable.credential, let value = try? await exec.credentials.value(for: credential) else {
                unreadable.append(variable.key)
                continue
            }
            items.append(KeyBundle.item(variable, value: value, in: portfolio))
        }
        guard !items.isEmpty else { io.err("error: the Keychain would not read any of them."); return CLIExit.failure }
        let params: [String: JSONValue] = ["items": JSONValue.fromEncodable(items), "replace": .bool(!keep)]
        guard let response = await remoteCall(RemoteEnvelope.secretsMethod, params) else { return CLIExit.failure }
        exec.audit.record(AuditEvent(actor: "cli", action: "remote.secrets.push",
                                     detail: "host=\(link.alias) names=\(items.compactMap(\.variable?.key).joined(separator: ","))",
                                     outcome: response.ok ? "ok" : "failed"))
        if asJSON { io.out(json(response)); return response.ok ? CLIExit.ok : CLIExit.failure }
        guard response.ok else { io.err("error: \(response.error ?? "\(link.hostName) refused them.")"); return CLIExit.failure }
        io.out(response.message ?? "Sent.")
        if !unreadable.isEmpty { io.err("Left out \(unreadable.count) the Keychain wouldn't read: \(unreadable.joined(separator: ", ")).") }
        return CLIExit.ok
    }
}
