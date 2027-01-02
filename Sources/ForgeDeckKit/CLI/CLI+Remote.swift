import Foundation

// Extended CLI commands for remote agent control: live terminal inspection/control, detailed plan inspection,
// plan & queue lifecycle control, issue triage, approved local recipe execution, alerts, MCP inventory,
// releases, audit logs, refresh, and quick notes.

extension CLI {
    private func callApp(_ method: String, params: [String: JSONValue] = [:], source: String = "cli") -> IPCResponse? {
        RemoteIPC.call(IPCRequest(method: method, params: params.isEmpty ? nil : params, source: source), location: store.location)
    }

    private func requireApp(_ method: String, params: [String: JSONValue] = [:], source: String = "cli") -> IPCResponse? {
        switch RemoteIPC.send(IPCRequest(method: method, params: params.isEmpty ? nil : params, source: source), location: store.location) {
        case .success(let response): return response
        case .failure(let why):
            io.err("error: " + why.message)
            return nil
        }
    }

    private func printIPC(_ response: IPCResponse, asJSON: Bool) -> Int32 {
        if asJSON {
            io.out(json(response))
            return response.ok ? CLIExit.ok : CLIExit.failure
        }
        if response.ok {
            if let message = response.message { io.out(message) }
            return CLIExit.ok
        } else {
            io.err("error: \(response.error ?? "request failed")")
            return CLIExit.failure
        }
    }

    // MARK: Live Overseer Bridge

    func tryLiveOverseerRequest(_ request: OverseerInbox.Request) -> Int32? {
        let method: String
        var params: [String: JSONValue] = [:]
        switch request.kind {
        case .switchAgent:
            method = "task.switch_agent"
            if let p = request.product { params["product"] = .string(p) }
            if let a = request.agent { params["agent"] = .string(a) }
        case .queue:
            method = "queue.add"
            if let p = request.product { params["product"] = .string(p) }
            if let plan = request.plan { params["plan"] = .string(plan.uuidString) }
        case .startQueue:
            method = "queue.start"
            if let at = request.at {
                let c = Calendar.current.dateComponents([.hour, .minute], from: at)
                if let h = c.hour, let m = c.minute { params["at"] = .string(String(format: "%02d:%02d", h, m)) }
            }
        case .groups:
            method = "groups.suggest"
            if let g = request.groups { params["groups"] = .object(g.mapValues(JSONValue.string)) }
        case .answer:
            method = "terminal.send"
            if let p = request.product { params["product"] = .string(p) }
            if let t = request.text { params["text"] = .string(t) }
        }
        guard let response = callApp(method, params: params, source: request.source) else { return nil }
        exec.audit.record(AuditEvent(actor: "cli", action: "overseer.request", product: request.product,
                                     detail: "kind=\(request.kind.rawValue) source=\(request.source) ipc=true", outcome: response.ok ? "ok" : "failed"))
        return printIPC(response, asJSON: false)
    }

    func extendedRequest(_ args: Arguments, source: String) -> Int32? {
        guard let sub = args.positional.first else { return nil }
        let rest = Array(args.positional.dropFirst())
        let asJSON = args.switches.contains("json")
        switch sub {
        case "approve":
            guard let slug = rest.first else {
                io.err("usage: \(Brand.cliName) request approve <product> [<plan id>] [--skip id,...] [--answer <step>.<n>=<text>]... [--auto-continue] [--review] [--force]")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            var answers: [String: JSONValue] = [:]
            for given in args.repeated["answer"] ?? [] {
                guard let parsed = FeaturePlans.answerArgument(given) else {
                    io.err("error: give an answer as <step>.<question number>=<text>, like --answer \"2.1=WCAG AAA\". `\(Brand.cliName) plan show \(slug)` numbers the questions.")
                    return CLIExit.usage
                }
                answers[parsed.key] = .string(parsed.answer)
            }
            if !answers.isEmpty { params["answers"] = .object(answers) }
            if rest.count > 1 { params["plan"] = .string(rest[1]) }
            if let skip = args.flags["skip"] {
                params["skip"] = .array(skip.split(separator: ",").map { .string(String($0).trimmingCharacters(in: .whitespaces)) })
            }
            if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(true) }
            if args.switches.contains("review") { params["review"] = .bool(true) }
            if args.switches.contains("force") { params["force"] = .bool(true) }
            if let note = args.flags["note"] { params["note"] = .string(note) }
            guard let response = requireApp("plan.approve", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "start-task":
            guard let slug = rest.first else {
                io.err("usage: \(Brand.cliName) request start-task <product> [<plan id>] [--agent <name>] [--model <model>] [--auto-continue] [--force]")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if rest.count > 1 { params["plan"] = .string(rest[1]) }
            if let agent = args.flags["agent"] { params["agent"] = .string(agent) }
            if let model = args.flags["model"] { params["model"] = .string(model) }
            if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(true) }
            if args.switches.contains("force") { params["force"] = .bool(true) }
            guard let response = requireApp("plan.start_task", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "pause", "resume", "restart":
            guard let slug = rest.first else {
                io.err("usage: \(Brand.cliName) request \(sub) <product> [<plan id>]")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if rest.count > 1 { params["plan"] = .string(rest[1]) }
            guard let response = requireApp("plan.\(sub)", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "stop-queue":
            guard let response = requireApp("queue.stop", source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "unqueue":
            guard let slug = rest.first else {
                io.err("usage: \(Brand.cliName) request unqueue <product> [<plan id>]")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if rest.count > 1 { params["plan"] = .string(rest[1]) }
            guard let response = requireApp("queue.remove", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "agent":
            guard let slug = rest.first else {
                io.err("usage: \(Brand.cliName) request agent <product> [--agent <name>] [--model <model>]")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if let agent = args.flags["agent"] { params["agent"] = .string(agent) }
            if let model = args.flags["model"] { params["model"] = .string(model) }
            guard let response = requireApp("agent.start", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        default:
            return nil
        }
    }

    // MARK: terminal

    func terminal(_ args: Arguments) -> Int32 {
        let action = args.positional.first ?? "list"
        let rest = Array(args.positional.dropFirst())
        let asJSON = args.switches.contains("json")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"

        switch action {
        case "list":
            var params: [String: JSONValue] = [:]
            let slug = rest.first ?? args.flags["product"]
            if let slug { params["product"] = .string(slug) }
            let response: IPCResponse
            switch RemoteIPC.send(IPCRequest(method: "terminal.list", params: params.isEmpty ? nil : params, source: source), location: store.location) {
            case .success(let r): response = r
            case .failure(let why): return terminalListFromLogs(product: slug, why: why, asJSON: asJSON)
            }
            guard response.ok else { return printIPC(response, asJSON: asJSON) }
            if asJSON {
                io.out(json(response.data ?? .array([])))
                return CLIExit.ok
            }
            let rows = response.data?.arrayValue ?? []
            if rows.isEmpty {
                io.out("No in-app terminals are open.")
                return CLIExit.ok
            }
            let now = Date.now
            for row in rows {
                let sid = row["shortID"]?.stringValue ?? "?"
                let state = row["state"]?.stringValue ?? "?"
                let title = row["title"]?.stringValue ?? ""
                let kind = row["kind"]?.stringValue ?? ""
                let paused = row["isPaused"]?.boolValue == true ? " (paused)" : ""
                let output = Self.isoDate(row["lastOutputAt"]?.stringValue).map { " · output \(RelativeTime.compact($0, now: now)) ago" } ?? ""
                io.out("\(sid)  \(state.padding(toLength: 14, withPad: " ", startingAt: 0))  \(kind.padding(toLength: 6, withPad: " ", startingAt: 0))  \(title)\(paused)\(output)")
            }
            return CLIExit.ok

        case "tail":
            guard let target = rest.first else {
                io.err("usage: \(Brand.cliName) terminal tail <session id | product> [--lines N] [--json]")
                return CLIExit.usage
            }
            let lines = args.flags["lines"].flatMap(Int.init) ?? 60
            let params: [String: JSONValue] = [
                "session": .string(target),
                "product": .string(target),
                "lines": .int(lines),
            ]
            let response: IPCResponse
            switch RemoteIPC.send(IPCRequest(method: "terminal.tail", params: params, source: source), location: store.location) {
            case .success(let r): response = r
            case .failure(let why): return terminalTailFromLog(target, lines: lines, why: why, asJSON: asJSON)
            }
            // The app has no live terminal by that name: an ended one may still have its saved log.
            guard response.ok else {
                if TerminalLog.find(target, location: store.location) != nil {
                    return terminalTailFromLog(target, lines: lines, why: nil, asJSON: asJSON)
                }
                return printIPC(response, asJSON: asJSON)
            }
            if asJSON {
                io.out(json(response.data ?? .null))
                return CLIExit.ok
            }
            let title = response.data?["title"]?.stringValue ?? target
            let state = response.data?["state"]?.stringValue ?? ""
            let output = Self.isoDate(response.data?["lastOutputAt"]?.stringValue).map { " · last output \(RelativeTime.compact($0, now: .now)) ago" } ?? ""
            io.out("── \(title) (\(state)\(output)) ──")
            io.out(response.data?["text"]?.stringValue ?? "")
            return CLIExit.ok

        case "watch":
            guard let target = rest.first else {
                io.err("usage: \(Brand.cliName) terminal watch <session id | product> [--timeout S] [--json]")
                return CLIExit.usage
            }
            let timeout = min(3_600, max(5, args.flags["timeout"].flatMap(Int.init) ?? 540))
            return terminalWatch(target, timeout: TimeInterval(timeout), source: source, asJSON: asJSON)

        case "send":
            guard let target = rest.first else {
                io.err("usage: \(Brand.cliName) terminal send <session id | product> <text | --esc | --ctrl-c | --enter>")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["session": .string(target), "product": .string(target)]
            if args.switches.contains("esc") {
                params["key"] = .string("esc")
            } else if args.switches.contains("ctrl-c") {
                params["key"] = .string("ctrl-c")
            } else if args.switches.contains("enter") {
                params["key"] = .string("enter")
            } else {
                var text = rest.dropFirst().joined(separator: " ")
                if text == "-" { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
                guard !text.isEmpty else {
                    io.err("usage: \(Brand.cliName) terminal send <session id | product> <text | --esc | --ctrl-c | --enter>")
                    return CLIExit.usage
                }
                params["text"] = .string(text)
            }
            guard let response = requireApp("terminal.send", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "close":
            guard let target = rest.first else {
                io.err("usage: \(Brand.cliName) terminal close <session id | product>")
                return CLIExit.usage
            }
            let params: [String: JSONValue] = ["session": .string(target), "product": .string(target)]
            guard let response = requireApp("terminal.close", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        default:
            io.err("usage: \(Brand.cliName) terminal list|tail|watch|send|close …")
            return CLIExit.usage
        }
    }

    static func isoDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        return ISO8601DateFormatter().date(from: text)
    }

    /// `terminal list` when the app cannot answer: the terminals it last saved, marked as such.
    private func terminalListFromLogs(product: String?, why: RemoteIPC.Failure, asJSON: Bool) -> Int32 {
        let saved = TerminalLog.list(store.location).filter { meta in
            product.map { meta.productSlug?.lowercased() == $0.lowercased() } ?? true
        }
        if asJSON {
            struct Saved: Encodable { var live: Bool; var reason: String; var terminals: [TerminalLog.Meta] }
            io.out(json(Saved(live: false, reason: why.message, terminals: saved)))
            return saved.isEmpty ? CLIExit.failure : CLIExit.ok
        }
        io.err("note: " + why.message)
        guard !saved.isEmpty else {
            io.err("error: no saved terminal logs either.")
            return CLIExit.failure
        }
        io.out("Saved terminals (not live; as the app last wrote them):")
        let now = Date.now
        for meta in saved {
            let output = meta.lastOutputAt.map { " · output \(RelativeTime.compact($0, now: now)) ago" } ?? ""
            io.out("\(meta.shortID)  \(meta.state.padding(toLength: 14, withPad: " ", startingAt: 0))  \(meta.title)\(output) · saved \(RelativeTime.compact(meta.updatedAt, now: now)) ago")
        }
        return CLIExit.ok
    }

    /// `terminal tail` from the saved log: when the app cannot answer, or the terminal has ended.
    private func terminalTailFromLog(_ target: String, lines: Int, why: RemoteIPC.Failure?, asJSON: Bool) -> Int32 {
        guard let meta = TerminalLog.find(target, location: store.location) else {
            if let why { io.err("error: " + why.message) }
            io.err("error: no saved terminal log matches \"\(target)\".")
            return CLIExit.failure
        }
        let entry = TerminalLog.read(meta, lines: min(TerminalLog.keepLines, max(1, lines)), location: store.location)
        if asJSON {
            struct Saved: Encodable { var live: Bool; var reason: String?; var terminal: TerminalLog.Meta; var text: String }
            io.out(json(Saved(live: false, reason: why?.message, terminal: meta, text: entry.lines.joined(separator: "\n"))))
            return CLIExit.ok
        }
        if let why { io.err("note: " + why.message + " Showing the saved log.") }
        let now = Date.now
        let output = meta.lastOutputAt.map { " · last output \(RelativeTime.compact($0, now: now)) ago" } ?? ""
        io.out("── \(meta.title) (\(meta.state)\(output) · saved \(RelativeTime.compact(meta.updatedAt, now: now)) ago) ──")
        io.out(entry.lines.joined(separator: "\n"))
        return CLIExit.ok
    }

    /// Follows one terminal: prints what it adds, and stops when it waits on the person, ends, or the time is up.
    /// Exit 0 when it stopped to wait on you or ended, 2 on timeout, 1 when it could not be read.
    private func terminalWatch(_ target: String, timeout: TimeInterval, source: String, asJSON: Bool) -> Int32 {
        let deadline = Date.now.addingTimeInterval(timeout)
        var previous: [String] = []
        var first = true
        var misses = 0
        struct Event: Encodable { var id: String; var title: String; var state: String; var lines: [String]; var ended: Bool; var needsPerson: Bool; var prompt: JSONValue? }
        while Date.now < deadline {
            let params: [String: JSONValue] = ["session": .string(target), "product": .string(target), "lines": .int(200)]
            switch RemoteIPC.send(IPCRequest(method: "terminal.tail", params: params, source: source), location: store.location) {
            case .failure(let why):
                misses += 1
                // A missed answer or two is the app being busy; keep going. Several in a row is a real problem.
                if misses >= 5 {
                    io.err("error: " + why.message)
                    return CLIExit.failure
                }
            case .success(let response):
                guard response.ok, let data = response.data else { return printIPC(response, asJSON: asJSON) }
                misses = 0
                let current = (data["text"]?.stringValue ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
                let fresh = first ? Array(current.suffix(20)) : TerminalLog.newLines(previous: previous, current: current)
                previous = current
                let title = data["title"]?.stringValue ?? target
                let state = data["state"]?.stringValue ?? ""
                let ended = data["isRunning"]?.boolValue == false
                let needsPerson = data["needsPerson"]?.boolValue == true
                if asJSON {
                    if !fresh.isEmpty || ended || needsPerson {
                        let event = Event(id: data["shortID"]?.stringValue ?? "", title: title, state: state, lines: fresh,
                                          ended: ended, needsPerson: needsPerson, prompt: data["prompt"])
                        io.out(json(event))
                    }
                } else {
                    if first { io.out("── watching \(title) (\(state)) · Ctrl-C to stop ──") }
                    for line in fresh { io.out(line) }
                }
                first = false
                if ended {
                    if !asJSON { io.out("── \(title) ended (\(state)) ──") }
                    return CLIExit.ok
                }
                if needsPerson {
                    if !asJSON {
                        io.out("── \(title) is waiting on you: \(state) ──")
                        if let question = data["prompt"]?["question"]?.stringValue, !question.isEmpty { io.out("   " + question) }
                        for choice in data["prompt"]?["choices"]?.arrayValue ?? [] {
                            io.out("   \(choice["number"]?.intValue.map(String.init) ?? "?"). \(choice["label"]?.stringValue ?? "")")
                        }
                        io.out("   Answer with: \(Brand.cliName) reply \(data["shortID"]?.stringValue ?? target) <answer>")
                    }
                    return CLIExit.ok
                }
            }
            Thread.sleep(forTimeInterval: 2)
        }
        if !asJSON { io.out("── stopped watching after \(Int(timeout)) seconds ──") }
        return 2
    }

    /// `agents access`: list each agent's access for hands-off work, or set one. The app stores it.
    func agentAccess(_ args: Arguments) -> Int32 {
        let asJSON = args.switches.contains("json")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        let rest = Array(args.positional.dropFirst())
        var params: [String: JSONValue] = [:]
        if let agent = rest.first {
            guard rest.count == 2 else {
                io.err("usage: \(Brand.cliName) agents access [<agent> ask|edits|auto|full]")
                return CLIExit.usage
            }
            params["agent"] = .string(agent)
            params["access"] = .string(rest[1].lowercased())
        }
        guard let response = requireApp("agents.access", params: params, source: source) else { return CLIExit.failure }
        guard response.ok else { return printIPC(response, asJSON: asJSON) }
        if asJSON {
            io.out(json(response.data ?? .array([])))
            return CLIExit.ok
        }
        if let message = response.message { io.out(message) }
        for row in response.data?.arrayValue ?? [] where row["installed"]?.boolValue == true {
            let name = row["name"]?.stringValue ?? "?"
            let access = row["access"]?.stringValue ?? "ask"
            let flags = (row["flags"]?.stringArrayValue ?? []).joined(separator: " ")
            let note = row["settable"]?.boolValue == false ? "  (set in its own config)" : flags.isEmpty ? "" : "  → \(flags)"
            io.out("\(name.padding(toLength: 20, withPad: " ", startingAt: 0))  \(access)\(note)")
        }
        return CLIExit.ok
    }

    // MARK: plan extended

    func planExtended(_ action: String, rest: [String], args: Arguments) -> Int32 {
        let asJSON = args.switches.contains("json")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        if action == "step" {
            return planStep(rest: rest, args: args, source: source)
        }
        if action == "critique", let sub = rest.first, sub == "accept" || sub == "dismiss" {
            let tail = Array(rest.dropFirst())
            guard let portfolio = loadPortfolio(), let product = product(tail.first, in: portfolio) else { return CLIExit.failure }
            let remaining = Array(tail.dropFirst())
            guard let findingNum = remaining.last.flatMap(Int.init) else {
                io.err("usage: \(Brand.cliName) plan critique \(sub) <product> [<plan id>] <finding-number>")
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["product": .string(product.slug), "finding": .int(findingNum)]
            if remaining.count >= 2 { params["plan"] = .string(remaining[0]) }
            guard let response = requireApp("plan.critique.\(sub)", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        }
        guard let portfolio = loadPortfolio(), let product = product(rest.first, in: portfolio) else { return CLIExit.failure }
        let planRef = rest.count > 1 ? rest[1] : nil

        if action == "show" {
            let plans = product.plans ?? []
            let found: FeaturePlan?
            if let planRef {
                let lower = planRef.lowercased()
                let matches = plans.filter { $0.id.uuidString.lowercased().hasPrefix(lower) || $0.name.lowercased() == lower }
                guard matches.count == 1 else {
                    io.err("error: \(matches.isEmpty ? "no" : "more than one") plan matches \"\(planRef)\".")
                    return CLIExit.failure
                }
                found = matches[0]
            } else {
                found = plans.last(where: { $0.phase == .executing }) ?? plans.last(where: { $0.phase == .ready }) ?? plans.last
            }
            guard let plan = found else {
                io.out("\(product.name) has no plans yet.")
                return CLIExit.ok
            }
            let checkpoints = PlanWorkspace.inspect(product).reports.filter { $0.checkpoint.plan == plan.id }
            if asJSON {
                struct PlanDetail: Encodable {
                    var product: String
                    var plan: FeaturePlan
                    var checkpoints: [PlanWorkspace.Checkpoint]
                }
                io.out(json(PlanDetail(product: product.slug, plan: plan, checkpoints: checkpoints.map(\.checkpoint))))
                return CLIExit.ok
            }
            io.out("\(plan.name)  [\(String(plan.id.uuidString.prefix(8)).lowercased())]  (\(plan.phase.rawValue))")
            if let summary = plan.summary, !summary.isEmpty { io.out("  \(summary)") }
            io.out("  progress: \(plan.progress.done)/\(plan.progress.total) steps · auto-continue: \(plan.autoContinue == true ? "on" : "off")")
            if let critique = plan.critique {
                io.out("  audit (\(critique.status.rawValue)): \(critique.summary ?? critique.line)")
                for (i, finding) in (critique.findings ?? []).enumerated() {
                    io.out("    [\(i + 1)] \(finding.change.rawValue): \(finding.title) — \(finding.detail)")
                }
            }
            for step in plan.steps {
                let mark = step.needsCheck ? "?" : step.isDone ? "✓" : step.isSkipped ? "–" : "○"
                io.out("  \(mark) \(step.id). \(step.title)" + (step.optional == true ? " (optional)" : ""))
                if let gate = step.gate?.line { io.out("      gate: \(gate)") }
                if step.needsCheck, let check = step.personCheck { io.out("      needs your check: \(check.action)") }
                for (n, question) in (step.questions ?? []).enumerated() {
                    let others = (question.choices ?? []).isEmpty ? "" : " (or: \((question.choices ?? []).joined(separator: " / ")))"
                    io.out("      Q\(step.id).\(n + 1): \(question.question)")
                    io.out("        " + (question.answer.map { "answered: \($0)" } ?? "if no one answers: \(question.prediction)\(others)"))
                }
                if let cp = checkpoints.last(where: { $0.checkpoint.task == step.id })?.checkpoint {
                    io.out("      checkpoint (\(cp.status.rawValue)): \(cp.summary)")
                    if !cp.blockers.isEmpty { io.out("      blockers: \(cp.blockers.joined(separator: "; "))") }
                }
                for note in (step.overseerNotes ?? []).suffix(2) {
                    io.out("      overseer: \(note)")
                }
            }
            return CLIExit.ok
        }

        var params: [String: JSONValue] = ["product": .string(product.slug)]
        // `--auto-continue on` reads "on" as a plan id; take a trailing on/off as the switch's value instead.
        var planArg = planRef
        if let value = planRef.flatMap(Self.onOff) {
            if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(value); planArg = rest.count > 2 ? rest[2] : nil }
            else if args.switches.contains("review") { params["review"] = .bool(value); planArg = rest.count > 2 ? rest[2] : nil }
        }
        if let planArg { params["plan"] = .string(planArg) }
        switch action {
        case "start":
            if params["autoContinue"] == nil {
                if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(true) }
                if args.switches.contains("no-auto-continue") { params["autoContinue"] = .bool(false) }
            }
            if args.switches.contains("force") { params["force"] = .bool(true) }
            if let agent = args.flags["agent"] { params["agent"] = .string(agent) }
            if let model = args.flags["model"] { params["model"] = .string(model) }
            if let note = args.flags["note"] { params["note"] = .string(note) }
            guard let response = requireApp("plan.start", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "critique":
            if let focus = args.flags["focus"] {
                params["focuses"] = .array(focus.split(separator: ",").map { .string(String($0).trimmingCharacters(in: .whitespaces)) })
            }
            if let agent = args.flags["agent"] { params["agent"] = .string(agent) }
            if let model = args.flags["model"] { params["model"] = .string(model) }
            if args.switches.contains("stop") { params["stop"] = .bool(true) }
            guard let response = requireApp("plan.critique", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "review":
            if rest.count > 2 { params["step"] = .string(rest[2]) }
            guard let response = requireApp("plan.review", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "mark-done":
            if rest.count > 2 { params["step"] = .string(rest[2]) }
            guard let response = requireApp("plan.mark_done", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "send-back":
            if rest.count > 2 { params["step"] = .string(rest[2]) }
            guard let response = requireApp("plan.send_back", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "done", "reopen":
            params["done"] = .bool(action == "done")
            guard let response = requireApp("plan.done", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "delete":
            guard let response = requireApp("plan.delete", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "config":
            if params["autoContinue"] == nil {
                if args.switches.contains("auto-continue") { params["autoContinue"] = .bool(true) }
                if args.switches.contains("no-auto-continue") { params["autoContinue"] = .bool(false) }
            }
            if params["review"] == nil {
                if args.switches.contains("review") { params["review"] = .bool(true) }
                if args.switches.contains("no-review") { params["review"] = .bool(false) }
            }
            if let onLimit = args.flags["on-limit"] { params["onLimit"] = .string(onLimit) }
            guard let response = requireApp("plan.config", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "fix-checkpoint":
            guard let response = requireApp("plan.fix_checkpoint", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        default:
            return CLIExit.usage
        }
    }

    /// on/off, true/false, yes/no as a Bool; nil for anything else.
    static func onOff(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "on", "true", "yes", "1": true
        case "off", "false", "no", "0": false
        default: nil
        }
    }

    func planListAll(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let phaseFilter = args.flags["phase"]?.lowercased()
        struct PortfolioPlanRow: Encodable {
            var product: String
            var productName: String
            var id: UUID
            var shortID: String
            var name: String
            var phase: String
            var done: Int
            var steps: Int
            var autoContinue: Bool
            var unreviewedCritique: Int
        }
        var rows: [PortfolioPlanRow] = []
        for product in portfolio.products where !product.isDemo && !product.isArchived {
            for plan in product.plans ?? [] {
                if let phaseFilter, plan.phase.rawValue != phaseFilter { continue }
                let unreviewed = (plan.critique?.findings ?? []).filter { $0.used != true }.count
                rows.append(PortfolioPlanRow(
                    product: product.slug, productName: product.name, id: plan.id,
                    shortID: String(plan.id.uuidString.prefix(8)).lowercased(),
                    name: plan.name, phase: plan.phase.rawValue, done: plan.progress.done,
                    steps: plan.progress.total, autoContinue: plan.autoContinue == true,
                    unreviewedCritique: unreviewed
                ))
            }
        }
        if args.switches.contains("json") {
            io.out(json(rows))
            return CLIExit.ok
        }
        if rows.isEmpty {
            io.out(phaseFilter.map { "No \($0) plans across the portfolio." } ?? "No plans across the portfolio.")
            return CLIExit.ok
        }
        for row in rows {
            let ac = row.autoContinue ? " · auto" : ""
            let crit = row.unreviewedCritique > 0 ? " · \(row.unreviewedCritique) critique" : ""
            io.out("\(row.product.padding(toLength: 18, withPad: " ", startingAt: 0))  \(row.shortID)  \(row.phase.padding(toLength: 10, withPad: " ", startingAt: 0))  \(row.done)/\(row.steps)  \(row.name)\(ac)\(crit)")
        }
        return CLIExit.ok
    }

    private func planStep(rest: [String], args: Arguments, source: String) -> Int32 {
        let asJSON = args.switches.contains("json")
        guard let sub = rest.first, ["add", "edit", "remove", "move"].contains(sub) else {
            io.err("usage: \(Brand.cliName) plan step add|edit|remove|move <product> [<plan id>] …")
            return CLIExit.usage
        }
        let tail = Array(rest.dropFirst())
        guard let portfolio = loadPortfolio(), let product = product(tail.first, in: portfolio) else { return CLIExit.failure }
        let rem = Array(tail.dropFirst())
        var params: [String: JSONValue] = ["product": .string(product.slug)]
        switch sub {
        case "add":
            let title = args.flags["title"] ?? (rem.count >= 2 ? rem[1] : rem.first) ?? ""
            guard !title.isEmpty else {
                io.err("usage: \(Brand.cliName) plan step add <product> [<plan id>] --title <text> [--detail <text>] [--after <step id> | --before <step id> | --at <position>]")
                return CLIExit.usage
            }
            let places = [args.flags["after"], args.flags["before"], args.flags["at"]].compactMap { $0 }
            guard places.count <= 1 else {
                io.err("error: give one of --after, --before, or --at.")
                return CLIExit.usage
            }
            if let after = args.flags["after"] { params["after"] = .string(after) }
            if let before = args.flags["before"] { params["before"] = .string(before) }
            if let at = args.flags["at"] {
                guard let position = Int(at), position >= 1 else {
                    io.err("error: --at takes a position from 1 (first).")
                    return CLIExit.usage
                }
                params["position"] = .int(position)
            }
            if args.flags["title"] != nil, let planRef = rem.first { params["plan"] = .string(planRef) }
            else if rem.count >= 2 { params["plan"] = .string(rem[0]) }
            params["title"] = .string(title)
            if let detail = args.flags["detail"] { params["detail"] = .string(detail) }
            guard let response = requireApp("plan.step.add", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "edit":
            guard let stepID = rem.last else {
                io.err("usage: \(Brand.cliName) plan step edit <product> [<plan id>] <step id> [--title <text>] [--detail <text>]")
                return CLIExit.usage
            }
            if rem.count >= 2 { params["plan"] = .string(rem[0]) }
            params["step"] = .string(stepID)
            if let title = args.flags["title"] { params["title"] = .string(title) }
            if let detail = args.flags["detail"] { params["detail"] = .string(detail) }
            // Run without a terminal (an agent's tool call or a script), not typed by the person: their own edits lock a
            // step against agent changes, an agent's don't.
            if isatty(STDIN_FILENO) == 0 { params["byAgent"] = .bool(true) }
            guard let response = requireApp("plan.step.edit", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "remove":
            guard let stepID = rem.last else {
                io.err("usage: \(Brand.cliName) plan step remove <product> [<plan id>] <step id>")
                return CLIExit.usage
            }
            if rem.count >= 2 { params["plan"] = .string(rem[0]) }
            params["step"] = .string(stepID)
            guard let response = requireApp("plan.step.remove", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        case "move":
            guard let stepID = rem.last else {
                io.err("usage: \(Brand.cliName) plan step move <product> [<plan id>] <step id> (--to <position> | --offset <-1|1>)")
                return CLIExit.usage
            }
            if rem.count >= 2 { params["plan"] = .string(rem[0]) }
            params["step"] = .string(stepID)
            if let to = args.flags["to"] {
                guard let position = Int(to), position >= 1 else {
                    io.err("error: --to takes a position from 1 (first).")
                    return CLIExit.usage
                }
                params["position"] = .int(position)
            } else {
                let offset = args.flags["offset"].flatMap(Int.init) ?? (args.switches.contains("up") ? -1 : args.switches.contains("down") ? 1 : 0)
                guard offset != 0 else {
                    io.err("error: pass --to <position>, or --offset -1 (up) or --offset 1 (down).")
                    return CLIExit.usage
                }
                params["offset"] = .int(offset)
            }
            guard let response = requireApp("plan.step.move", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        default:
            return CLIExit.usage
        }
    }

    // MARK: attention (portfolio-wide blocked / waiting / asking / ready / alerts rollup)

    struct AttentionItem: Encodable, Hashable {
        var kind: String
        var product: String
        var title: String
        var detail: String
        var id: String?
        /// The terminal to answer, when an agent waits at its prompt.
        var session: String?
        /// What the agent on screen asks, with any numbered choices.
        var prompt: AgentPrompt?
        /// The command that answers it.
        var reply: String?

        /// The same thing waiting across two looks, even when its wording changed a little.
        var key: String { [kind, product, id ?? "", session ?? "", prompt?.question ?? title].joined(separator: "|") }
    }

    /// Everything that needs the person, and whether the app answered for its live terminals.
    func attentionItems(portfolio: Portfolio, source: String) -> (items: [AttentionItem], appRunning: Bool) {
        let cache = store.loadCache()
        let overseer = OverseerStatus.read(store.location)
        let work = WorkStatus.make(portfolio: portfolio, overseer: overseer)
        var items: [AttentionItem] = []

        // 1. Agents in the app's terminals that are asking something or finished their turn. Only the running app sees them.
        let listed = RemoteIPC.send(IPCRequest(method: "terminal.list", source: source), location: store.location)
        let terminals = try? listed.get()
        // Running but not answering is its own problem: nothing from away works until it answers again.
        if case .failure(.noResponse(let why)) = listed {
            items.append(AttentionItem(kind: "app_not_answering", product: "portfolio",
                                       title: "\(Brand.name) is running but not answering (\(why))",
                                       detail: "Live terminals, replies, and plan control from away fail until it answers. Saved terminal logs still read.",
                                       reply: "\(Brand.cliName) terminal tail <product>   (reads the saved log)"))
        }
        let rows = terminals?.ok == true ? (terminals?.data?.arrayValue ?? []) : []
        var answeredPlans = Set<String>()
        for row in rows where row["needsPerson"]?.boolValue == true && row["isForgeRemote"]?.boolValue != true {
            let sid = row["shortID"]?.stringValue ?? ""
            let slug = row["productSlug"]?.stringValue ?? "portfolio"
            let state = row["state"]?.stringValue ?? ""
            let prompt = AgentPrompt(json: row["prompt"])
            if let plan = row["planID"]?.stringValue { answeredPlans.insert(String(plan.prefix(8)).lowercased()) }
            let asking = prompt.map { $0.question.isEmpty ? "Waiting on a choice" : $0.question } ?? state
            let detail = prompt.map { $0.choices.isEmpty ? "" : $0.choiceLine } ?? (row["activity"]?.stringValue ?? "")
            items.append(AttentionItem(kind: prompt == nil ? "your_turn" : "question", product: slug,
                                       title: "\(row["title"]?.stringValue ?? "Terminal") · \(asking)",
                                       detail: detail, id: nil, session: sid, prompt: prompt,
                                       reply: "\(Brand.cliName) reply \(sid) \(prompt?.choices.isEmpty == false ? "<number>" : "\"<answer>\"")"))
        }

        // 2. Blocked / waiting / out-of-usage / idle plan tasks from the overseer, unless a live terminal above already shows it.
        //    An approved plan nothing runs, with auto-continue off, waits on the person too.
        for plan in work.plans {
            let short = String(plan.planID.uuidString.prefix(8)).lowercased()
            guard let state = plan.state else {
                if work.live {
                    items.append(AttentionItem(kind: "plan_idle", product: plan.slug,
                                               title: "\(plan.plan) · approved, but no task is running",
                                               detail: "Task \(plan.taskNumber)/\(plan.taskCount) is next. Auto-continue is \(plan.autoContinue ? "on" : "off").",
                                               id: short,
                                               reply: "\(Brand.cliName) plan start \(plan.slug) \(short) --auto-continue"))
                }
                continue
            }
            let lower = state.lowercased()
            guard !(answeredPlans.contains(short) && lower.contains("waiting")) else { continue }
            if lower.contains("waiting") || lower.contains("blocked") || lower.contains("usage") || lower.contains("idle") || lower.contains("stopped") {
                let output = WorkStatus.outputLine(state: state, since: plan.since, lastOutput: plan.lastOutput, now: .now)
                items.append(AttentionItem(kind: "task", product: plan.slug,
                                           title: "\(plan.plan) · Task \(plan.stepID) (\(state))",
                                           detail: (plan.detail ?? state) + (output.map { " · " + $0 } ?? ""), id: short,
                                           reply: lower.contains("waiting") ? "\(Brand.cliName) reply \(plan.slug) \"<answer>\"" : nil))
            }
        }
        // 3. Failed verification checks, unreadable checkpoints, ready plans, and unreviewed critiques
        for product in portfolio.products where !product.isDemo && !product.isArchived {
            let inspect = PlanWorkspace.inspect(product)
            for prob in inspect.problems {
                items.append(AttentionItem(kind: "checkpoint", product: product.slug,
                                           title: "Unreadable checkpoint (task \(prob.task))",
                                           detail: prob.problem,
                                           id: String(prob.plan.uuidString.prefix(8)).lowercased()))
            }
            for plan in product.plans ?? [] {
                let short = String(plan.id.uuidString.prefix(8)).lowercased()
                if plan.phase == .ready || plan.phase == .executing {
                    let missing = PlanInputs.missing(in: plan, root: product.primaryCheckout?.path)
                    if !missing.isEmpty {
                        items.append(AttentionItem(kind: "missing_inputs", product: product.slug,
                                                   title: "\(plan.name) · names files that are not there",
                                                   detail: PlanInputs.message(missing, plan: plan.name), id: short))
                    }
                }
                if plan.phase == .ready {
                    let findings = (plan.critique?.findings ?? []).filter { $0.used != true }.count
                    let questions = plan.steps.reduce(0) { $0 + ($1.questions ?? []).filter { $0.answer == nil }.count }
                    items.append(AttentionItem(kind: "plan_ready", product: product.slug,
                                               title: "Plan ready to review: \(plan.name)",
                                               detail: "\(plan.steps.count) steps" + (findings > 0 ? " · \(findings) unreviewed critique findings" : "")
                                                   + (questions > 0 ? " · \(questions) open question\(questions == 1 ? "" : "s") with predictions" : ""),
                                               id: short,
                                               reply: "\(Brand.cliName) plan show \(product.slug) \(short), then \(Brand.cliName) request approve \(product.slug) \(short)"
                                                   + (questions > 0 ? " [--answer <step>.<n>=<text>]" : "")))
                } else if plan.phase == .executing {
                    for step in plan.steps where step.gate?.verify == .failed {
                        items.append(AttentionItem(kind: "check_failed", product: product.slug,
                                                   title: "\(plan.name) · Task \(step.id) check failed",
                                                   detail: step.gate?.verifySummary ?? "Verification check failed", id: short))
                    }
                    for group in plan.checkGroups {
                        let ids = group.steps.map(\.id)
                        items.append(AttentionItem(kind: "needs_check", product: product.slug,
                                                   title: "\(plan.name) · Task\(ids.count == 1 ? "" : "s") \(ids.joined(separator: ", ")) built, needs your check",
                                                   detail: group.check.action, id: short,
                                                   reply: "\(Brand.cliName) plan mark-done \(product.slug) \(short) \(ids[ids.count - 1])   (when it passes)"))
                    }
                }
            }
        }
        // 4. Open incidents needing attention
        for incident in cache.incidents where incident.needsAttention() {
            items.append(AttentionItem(kind: "alert", product: incident.productID.flatMap { portfolio.product(id: $0)?.slug } ?? "portfolio",
                                       title: incident.title, detail: incident.detail,
                                       id: String(incident.id.uuidString.prefix(8)).lowercased()))
        }
        return (items, terminals != nil)
    }

    /// The longest `attention --wait` waits: under the ten minutes an agent's shell command may run.
    static let attentionWaitDefault = 540
    static let attentionWaitMax = 3_600

    func attentionCommand(_ args: Arguments) async -> Int32 {
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        let asJSON = args.switches.contains("json")
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        var (items, appRunning) = attentionItems(portfolio: portfolio, source: source)

        if args.switches.contains("wait") {
            let limit = min(Self.attentionWaitMax, max(5, args.flags["timeout"].flatMap(Int.init) ?? Self.attentionWaitDefault))
            let seen = Set(items.map(\.key))
            let deadline = Date.now.addingTimeInterval(TimeInterval(limit))
            var fresh: [AttentionItem] = []
            while fresh.isEmpty, Date.now < deadline {
                try? await Task.sleep(for: .seconds(min(5, max(0.5, deadline.timeIntervalSinceNow))))
                guard let current = loadPortfolio() else { return CLIExit.failure }
                (items, appRunning) = attentionItems(portfolio: current, source: source)
                fresh = items.filter { !seen.contains($0.key) }
            }
            if asJSON {
                struct Waited: Encodable { var timedOut: Bool; var appRunning: Bool; var new: [AttentionItem]; var items: [AttentionItem] }
                io.out(json(Waited(timedOut: fresh.isEmpty, appRunning: appRunning, new: fresh, items: items)))
                return CLIExit.ok
            }
            if fresh.isEmpty {
                io.out("Nothing new needs you after \(limit / 60 > 0 ? "\(limit / 60) min" : "\(limit) s"). \(items.count) item\(items.count == 1 ? "" : "s") still open.")
                return CLIExit.ok
            }
            io.out("New:")
            printAttention(fresh)
            return CLIExit.ok
        }

        if asJSON {
            io.out(json(items))
            return CLIExit.ok
        }
        if !appRunning {
            io.out("(\(Brand.name) is not running, so agents in its terminals were not checked.)")
        }
        if items.isEmpty {
            io.out("Nothing blocked or waiting on you across the portfolio.")
            return CLIExit.ok
        }
        printAttention(items)
        return CLIExit.ok
    }

    private func printAttention(_ items: [AttentionItem]) {
        for item in items {
            let ref = (item.session ?? item.id).map { " [\($0)]" } ?? ""
            io.out("\(item.kind.padding(toLength: 12, withPad: " ", startingAt: 0))  \(item.product.padding(toLength: 16, withPad: " ", startingAt: 0))  \(item.title)\(ref)")
            if !item.detail.isEmpty { io.out("              \(item.detail)") }
            if let reply = item.reply { io.out("              → \(reply)") }
        }
    }

    // MARK: reply (answer an agent waiting at its prompt)

    func reply(_ args: Arguments) -> Int32 {
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        let asJSON = args.switches.contains("json")
        let usage = "usage: \(Brand.cliName) reply <session id | product> <answer | -> [--esc]   (a choice number, its words, or text)"
        guard let target = args.positional.first else {
            io.err(usage)
            return CLIExit.usage
        }
        var answer = args.positional.dropFirst().joined(separator: " ")
        if answer == "-" { answer = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        let escape = args.switches.contains("esc")
        guard escape || !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            io.err(usage)
            return CLIExit.usage
        }
        var params: [String: JSONValue] = ["session": .string(target), "product": .string(target)]
        if !answer.isEmpty { params["answer"] = .string(answer) }
        if escape { params["escape"] = .bool(true) }
        guard let response = requireApp("terminal.reply", params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: asJSON)
    }

    // MARK: git status | fetch | sync

    func gitCommand(_ args: Arguments) -> Int32 {
        let action = args.positional.first ?? "status"
        let rest = Array(args.positional.dropFirst())
        let asJSON = args.switches.contains("json")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"

        switch action {
        case "status":
            guard let portfolio = loadPortfolio() else { return CLIExit.failure }
            let candidates = GitSync.candidates(in: portfolio, cache: store.loadCache())
            if asJSON {
                struct SyncRow: Encodable {
                    var product: String; var checkout: String; var branch: String; var dirty: Int; var ahead: Int; var behind: Int; var stashes: Int; var ciFailing: Bool; var summary: String
                }
                let rows = candidates.map { SyncRow(product: $0.productSlug, checkout: $0.checkoutName, branch: $0.branch, dirty: $0.dirtyCount, ahead: $0.ahead, behind: $0.behind, stashes: $0.stashes, ciFailing: $0.ciFailing, summary: $0.summary) }
                io.out(json(rows))
                return CLIExit.ok
            }
            if candidates.isEmpty {
                io.out("All real Git repositories are clean and up to date (non-repos skipped).")
                return CLIExit.ok
            }
            for c in candidates {
                let ci = c.ciFailing ? " [CI failing]" : ""
                io.out("\(c.productSlug.padding(toLength: 18, withPad: " ", startingAt: 0))  \(c.branch.padding(toLength: 14, withPad: " ", startingAt: 0))  \(c.summary)\(ci)")
            }
            return CLIExit.ok

        case "fetch":
            guard let response = requireApp("git.fetch_all", source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        case "sync":
            var params: [String: JSONValue] = [:]
            if args.switches.contains("stop") {
                params["stop"] = .bool(true)
            } else if let slug = rest.first, !args.switches.contains("all") {
                params["product"] = .string(slug)
            }
            if args.switches.contains("skip-failing-ci") { params["skipFailingCI"] = .bool(true) }
            guard let response = requireApp("git.sync", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)

        default:
            io.err("usage: \(Brand.cliName) git status [--json] | git fetch | git sync [<product> | --all] [--stop]")
            return CLIExit.usage
        }
    }

    // MARK: skills suggest / enable / disable

    func skillsAction(_ action: String, rest: [String], args: Arguments) -> Int32 {
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        let asJSON = args.switches.contains("json")
        guard let slug = rest.first else {
            io.err("usage: \(Brand.cliName) skills \(action) <product>" + (action == "suggest" ? " [--brief <text>]" : " <skill-id>"))
            return CLIExit.usage
        }
        if action == "suggest" {
            var params: [String: JSONValue] = ["product": .string(slug)]
            if let brief = args.flags["brief"] { params["brief"] = .string(brief) }
            guard let response = requireApp("skills.suggest", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        }
        guard let skillID = rest.dropFirst().first else {
            io.err("usage: \(Brand.cliName) skills \(action) <product> <skill-id>")
            return CLIExit.usage
        }
        let params: [String: JSONValue] = ["product": .string(slug), "skill": .string(skillID), "active": .bool(action == "enable")]
        guard let response = requireApp("skills.toggle", params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: asJSON)
    }

    // MARK: issue done / reopen / plan

    func issueAction(_ action: String, rest: [String], args: Arguments) -> Int32 {
        guard let slug = rest.first, rest.count >= 2 else {
            io.err("usage: \(Brand.cliName) issue \(action) <product> <id>...")
            return CLIExit.usage
        }
        let ids = Array(rest.dropFirst())
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        let method = action == "plan" ? "issue.plan" : "issue.done"
        var params: [String: JSONValue] = [
            "product": .string(slug),
            "ids": .array(ids.map(JSONValue.string)),
        ]
        if action != "plan" { params["done"] = .bool(action == "done") }
        guard let response = requireApp(method, params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: args.switches.contains("json"))
    }

    // MARK: actions run

    func actionsRun(_ args: Arguments) -> Int32 {
        let rest = Array(args.positional.dropFirst())
        guard let slug = rest.first, rest.count >= 2 else {
            io.err("usage: \(Brand.cliName) actions run <product> <label>")
            return CLIExit.usage
        }
        let label = rest.dropFirst().joined(separator: " ")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        guard let response = requireApp("action.run", params: ["product": .string(slug), "label": .string(label)], source: source) else {
            return CLIExit.failure
        }
        return printIPC(response, asJSON: args.switches.contains("json"))
    }

    // MARK: alerts

    func alerts(_ args: Arguments) -> Int32 {
        let asJSON = args.switches.contains("json")
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        if let first = args.positional.first, first == "ack" || first == "snooze" {
            guard let id = args.positional.dropFirst().first else {
                io.err("usage: \(Brand.cliName) alerts \(first) <id>" + (first == "snooze" ? " [--hours N]" : ""))
                return CLIExit.usage
            }
            var params: [String: JSONValue] = ["id": .string(id)]
            if first == "snooze", let h = args.flags["hours"].flatMap(Double.init) { params["hours"] = .double(h) }
            guard let response = requireApp("alerts.\(first)", params: params, source: source) else { return CLIExit.failure }
            return printIPC(response, asJSON: asJSON)
        }
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let cache = store.loadCache()
        let filterProduct = args.flags["product"].flatMap { portfolio.product(slug: $0) }
        if args.flags["product"] != nil, filterProduct == nil {
            io.err("error: no product \"\(args.flags["product"] ?? "")\".")
            return CLIExit.failure
        }
        let showAll = args.switches.contains("all")
        let incidents = cache.incidents.filter { incident in
            if !showAll && !incident.isOpen { return false }
            if let filterProduct, incident.productID != filterProduct.id { return false }
            return true
        }
        struct AlertRow: Encodable {
            var id: String
            var uuid: UUID
            var product: String?
            var rule: String
            var state: String
            var title: String
            var detail: String
            var openedAt: Date
        }
        let rows = incidents.map { incident in
            let state = !incident.isOpen ? "resolved" : incident.acknowledgedAt != nil ? "acknowledged" : (incident.snoozedUntil.map { $0 > .now } == true) ? "snoozed" : "open"
            return AlertRow(id: String(incident.id.uuidString.prefix(8)).lowercased(), uuid: incident.id,
                            product: incident.productID.flatMap { portfolio.product(id: $0)?.slug },
                            rule: incident.rule.rawValue, state: state,
                            title: incident.title, detail: incident.detail, openedAt: incident.openedAt)
        }
        if asJSON {
            io.out(json(rows))
            return CLIExit.ok
        }
        if rows.isEmpty {
            io.out(showAll ? "No incidents recorded." : "No open alerts.")
            return CLIExit.ok
        }
        for row in rows {
            let prod = row.product.map { " [\($0)]" } ?? ""
            io.out("\(row.id)  \(row.state.padding(toLength: 12, withPad: " ", startingAt: 0))  \(row.title)\(prod)")
            if !row.detail.isEmpty { io.out("          \(row.detail)") }
        }
        return CLIExit.ok
    }

    // MARK: mcp inventory

    func mcp(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let entries = MCPInventory.configured(home: FileManager.default.homeDirectoryForCurrentUser)
        struct MCPRow: Encodable {
            var product: String?
            var name: String
            var transport: String
            var whereTitle: String
            var reach: String
            var production: Bool
        }
        var rows: [MCPRow] = []
        if let slug = args.positional.first {
            guard let product = product(slug, in: portfolio) else { return CLIExit.failure }
            let repoEntries = product.checkouts.flatMap { MCPInventory.repositoryServers(checkout: $0.path) }
            let connections = MCPInventory.connections(for: product, entries: entries + repoEntries)
            rows = connections.map {
                MCPRow(product: product.slug, name: $0.entry.name, transport: $0.entry.transport.rawValue,
                       whereTitle: $0.entry.whereTitle, reach: $0.reachTitle, production: $0.isProduction)
            }
        } else {
            let allRepoEntries = portfolio.products.filter { !$0.isDemo }.flatMap { $0.checkouts.flatMap { MCPInventory.repositoryServers(checkout: $0.path) } }
            let allEntries = entries + allRepoEntries
            var matched = Set<String>()
            for product in portfolio.products where !product.isDemo {
                for conn in MCPInventory.connections(for: product, entries: allEntries) {
                    matched.insert(conn.entry.id)
                    rows.append(MCPRow(product: product.slug, name: conn.entry.name, transport: conn.entry.transport.rawValue,
                                       whereTitle: conn.entry.whereTitle, reach: conn.reachTitle, production: conn.isProduction))
                }
            }
            for entry in allEntries where !matched.contains(entry.id) {
                rows.append(MCPRow(product: nil, name: entry.name, transport: entry.transport.rawValue,
                                   whereTitle: entry.whereTitle, reach: entry.reach.title, production: false))
            }
        }
        if args.switches.contains("json") {
            io.out(json(rows))
            return CLIExit.ok
        }
        if rows.isEmpty {
            io.out("No MCP servers found.")
            return CLIExit.ok
        }
        for row in rows {
            let prod = row.product ?? "unmatched"
            let flag = row.production ? " [PRODUCTION]" : ""
            io.out("\(row.name.padding(toLength: 20, withPad: " ", startingAt: 0))  \(prod.padding(toLength: 18, withPad: " ", startingAt: 0))  \(row.transport.uppercased()) · \(row.whereTitle) · \(row.reach)\(flag)")
        }
        return CLIExit.ok
    }

    // MARK: releases

    func releases(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        let cache = store.loadCache()
        let local = product.primaryCheckout.flatMap { LocalRelease.detect(in: $0.path) }
        struct ReleaseRow: Encodable {
            var source: String
            var version: String?
            var detail: String
        }
        var rows: [ReleaseRow] = []
        if let local {
            for fact in local.facts {
                rows.append(ReleaseRow(source: "local:\(fact.source.rawValue)", version: fact.version, detail: fact.file))
            }
        }
        for channel in product.releaseChannels ?? [] {
            let obs = cache.releases?[channel.id]
            let detail = obs?.problem?.title ?? ((obs?.detail.isEmpty == false) ? obs!.detail : channel.pageURL)
            rows.append(ReleaseRow(source: "\(channel.kind.rawValue):\(channel.package)", version: obs?.version, detail: detail))
        }
        if args.switches.contains("json") {
            io.out(json(rows))
            return CLIExit.ok
        }
        if rows.isEmpty {
            io.out("No local version markers or tracked release channels for \(product.name).")
            return CLIExit.ok
        }
        for row in rows {
            io.out("\((row.version ?? "unknown").padding(toLength: 12, withPad: " ", startingAt: 0))  \(row.source)  (\(row.detail))")
        }
        return CLIExit.ok
    }

    // MARK: audit

    func auditCommand(_ args: Arguments) -> Int32 {
        let limit = min(500, max(1, args.flags["limit"].flatMap(Int.init) ?? 30))
        let filterSlug = args.flags["product"]
        let events = AuditLog(location: store.location).read(limit: limit * 2).filter { event in
            guard let filterSlug else { return true }
            return event.product == filterSlug
        }.prefix(limit)
        if args.switches.contains("json") {
            io.out(json(Array(events)))
            return CLIExit.ok
        }
        if events.isEmpty {
            io.out("No audit events found.")
            return CLIExit.ok
        }
        for event in events {
            let prod = event.product.map { " [\($0)]" } ?? ""
            let detail = event.detail.isEmpty ? "" : " · \(event.detail)"
            io.out("\(RelativeTime.short(event.at).padding(toLength: 10, withPad: " ", startingAt: 0))  \(event.action)\(prod)  (\(event.outcome))\(detail)")
        }
        return CLIExit.ok
    }

    // MARK: refresh & notes

    /// `product add <folder>`: the app checks the folder and adds it, as Add Product does.
    func productAdd(_ args: Arguments) -> Int32 {
        guard args.positional.first == "add", args.positional.count == 2 else {
            io.err("usage: \(Brand.cliName) product add <folder> [--name <name>] [--group <group>] [--json]")
            return CLIExit.usage
        }
        // A shell user may type a path relative to where they are; the app needs the full one.
        let typed = args.positional[1]
        let path = typed.hasPrefix("/") || typed.hasPrefix("~") ? typed
            : URL(fileURLWithPath: typed, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)).standardizedFileURL.path
        var params: [String: JSONValue] = ["path": .string(path)]
        if let name = args.flags["name"] { params["name"] = .string(name) }
        if let group = args.flags["group"] { params["group"] = .string(group) }
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        guard let response = requireApp(FolderImport.ipcMethod, params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: args.switches.contains("json"))
    }

    func refreshCommand(_ args: Arguments) -> Int32 {
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        var params: [String: JSONValue] = [:]
        if let slug = args.positional.first { params["product"] = .string(slug) }
        guard let response = requireApp("refresh", params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: args.switches.contains("json"))
    }

    func notesCommand(_ args: Arguments) -> Int32 {
        guard args.positional.first == "add" else {
            io.err("usage: \(Brand.cliName) notes add <text> [--product <product>]")
            return CLIExit.usage
        }
        let text = args.positional.dropFirst().joined(separator: " ")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            io.err("usage: \(Brand.cliName) notes add <text> [--product <product>]")
            return CLIExit.usage
        }
        var params: [String: JSONValue] = ["text": .string(text)]
        if let slug = args.flags["product"] { params["product"] = .string(slug) }
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        guard let response = requireApp("notes.add", params: params, source: source) else { return CLIExit.failure }
        return printIPC(response, asJSON: args.switches.contains("json"))
    }
}
