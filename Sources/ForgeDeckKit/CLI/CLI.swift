import Foundation

// The `forgedeck` command line. The app binary runs this when it is started as
// `forgedeck` (a symlink) or with a CLI command as its first argument, so the CLI
// has the app's code signature and reads the same Keychain items without a second
// trust decision.
//
// Read commands read portfolio.json and cache.json. Nothing here writes them: the app
// is the only writer. The CLI appends audit events and nothing else.
//
// JSON output is stable: keys are only ever added. No command prints a secret value.

public struct CLIOutput: Sendable {
    public var out: @Sendable (String) -> Void
    public var err: @Sendable (String) -> Void

    public init(out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void) {
        self.out = out
        self.err = err
    }

    public static let standard = CLIOutput(
        out: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
        err: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
}

public final class CapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var outLines: [String] = []
    private var errLines: [String] = []
    public init() {}
    public var output: CLIOutput {
        CLIOutput(out: { line in self.lock.withLock { self.outLines.append(line) } },
                  err: { line in self.lock.withLock { self.errLines.append(line) } })
    }
    public var stdout: String { lock.withLock { outLines.joined(separator: "\n") } }
    public var stderr: String { lock.withLock { errLines.joined(separator: "\n") } }
}

public enum CLIExit {
    public static let ok: Int32 = 0
    public static let failure: Int32 = 1
    /// Several products fit: the agent asks which one.
    public static let ambiguous: Int32 = 2
    public static let usage: Int32 = 64
    public static let denied: Int32 = 77
}

public struct CLI: Sendable {
    public static let version = "0.30.8"
    public static let commands = ["list", "find", "status", "open", "doctor", "env", "product", "run", "blueprint", "skills", "leads", "actions", "exec", "secret", "context", "pack", "agent", "links", "link", "memory", "issue", "plan", "ci", "usage", "agents", "request", "terminal", "alerts", "attention", "reply", "git", "mcp", "releases", "audit", "refresh", "notes", "mcp-server", "remote", "help", "version"]

    public var store: PortfolioStore
    public var io: CLIOutput
    public var exec: ExecService
    public var launcher: TerminalLauncher
    public var doctor: ConnectionDoctor
    /// Starts the child for `exec`. Replaceable in tests.
    public var spawn: @Sendable (ExecPlan, Bool) async -> Int32
    /// Calls the paired host for `remote`. Replaceable in tests.
    public var remoteClient = RemoteMacClient()

    public init(store: PortfolioStore = PortfolioStore(), io: CLIOutput = .standard, exec: ExecService? = nil,
                launcher: TerminalLauncher? = nil, doctor: ConnectionDoctor = ConnectionDoctor(),
                spawn: (@Sendable (ExecPlan, Bool) async -> Int32)? = nil) {
        self.store = store
        self.io = io
        self.exec = exec ?? ExecService(audit: AuditLog(location: store.location))
        self.launcher = launcher ?? TerminalLauncher(launchDirectory: store.location.launchDirectory)
        self.doctor = doctor
        self.spawn = spawn ?? { plan, redact in await ChildProcess.run(plan, redactOutput: redact) }
    }

    /// True when the process arguments ask for the CLI instead of the window.
    public static func isInvocation(arguments: [String]) -> Bool {
        let name = arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        if name == Brand.cliName { return true }
        guard arguments.count > 1 else { return false }
        return commands.contains(arguments[1]) || ["--help", "-h", "--version"].contains(arguments[1])
    }

    public static let help = """
    \(Brand.cliName) — read your \(Brand.name) portfolio and run approved commands from a terminal.

    USAGE
      \(Brand.cliName) list [--json]
      \(Brand.cliName) find [<words> | <number>] [--json]  (numbered list of products with a folder here; or the one the words mean)
      \(Brand.cliName) status [--json]               (what agents are working on now: each plan's task N/M, its state, usage left)
      \(Brand.cliName) status <product> [--json]
      \(Brand.cliName) open <product> [--checkout <name>] [--terminal <name>] [--editor]
      \(Brand.cliName) doctor [--product <product>] [--ssh <host-alias>] [--json]
      \(Brand.cliName) env list <product> --environment <name> [--profile <name>] [--json]
      \(Brand.cliName) product add <folder> [--name <name>] [--group <group>] [--json]  (add a project folder as a product; the app must be open)
      \(Brand.cliName) env check <product>        (checks .forgedeck/environments.json, changes nothing)
      \(Brand.cliName) run check <product>        (checks .forgedeck/run.json, changes nothing)
      \(Brand.cliName) blueprint check <product>  (checks .forgedeck/blueprint.json, changes nothing)
      \(Brand.cliName) skills <product> [--json] | skills check <product>  (skills chosen for the product; checks .forgedeck/skills.json)
      \(Brand.cliName) leads <product> [--json]   (what each metrics source last delivered: counts, newest lead, problems)
      \(Brand.cliName) actions list <product> [--json]
      \(Brand.cliName) actions run <product> <label>   (run an approved, non-production local action)
      \(Brand.cliName) exec --product <product> --environment <name> --profile <name> -- <program> [args...]
      \(Brand.cliName) secret list <product> [--env <environment>] [--json]  (secret names and fields, never values)
      \(Brand.cliName) secret put <product> <NAME> [--env development|staging|production|preview[,…]] [--fields] [--replace] [--note <text>]  (value on stdin; --fields reads NAME=value lines into one secret)
      \(Brand.cliName) secret run <product> [--env <environment>] -- <program> [args...]  (the product's secrets in the program's environment; output masked)
      \(Brand.cliName) context <product> [--write]
      \(Brand.cliName) memory <product> [--json]     (rules and key facts agents read first, with their ids)
      \(Brand.cliName) memory add <product> <text> [--kind rule|note]
      \(Brand.cliName) memory edit <product> <id> [<text>] [--kind rule|note]
      \(Brand.cliName) memory remove <product> <id>...
      \(Brand.cliName) memory merge <product> <id> <id>... --into <text> [--kind rule|note]  (one item replaces several)
      \(Brand.cliName) memory apply <product> <file | ->  ({"add": [...], "edit": [...], "remove": [...]}, as in .forgedeck/memory.json)
      \(Brand.cliName) issue add <product> <text> [--notes <text>] [--json]  (adds to the product's Issues list; text "-" reads stdin)
      \(Brand.cliName) issue list <product> [--all] [--json]  (open items, any still waiting for the app, and open GitHub issues not in the list)
      \(Brand.cliName) issue done|reopen|plan <product> <id>...  (close, reopen, or start a plan from local issues)
      \(Brand.cliName) plan add <product> <file | -> [--brief <text>] [--agent <name>] [--json]  (a plan you wrote, ready to review in Plans)
      \(Brand.cliName) plan check <product> <file | ->  (checks a plan file and queues nothing)
      \(Brand.cliName) plan list [<product> | --all] [--phase ready|executing|done] [--json]  (plans, state, and progress)
      \(Brand.cliName) plan show <product> [<plan id>] [--json]  (steps, gates, checkpoints, critique findings)
      \(Brand.cliName) plan start <product> [<plan id>] [--auto-continue] [--force]  (approve a ready plan, or start the next task nothing runs)
      \(Brand.cliName) plan step add <product> [<plan id>] --title <text> [--detail <text>] [--after <id> | --before <id> | --at <n>]
      \(Brand.cliName) plan step move <product> [<plan id>] <step id> (--to <n> | --offset <-1|1>)
      \(Brand.cliName) plan step edit|remove <product> [<plan id>] <step id> ...  (edit plan steps)
      \(Brand.cliName) plan config <product> [<plan id>] [--auto-continue [on|off]] [--no-auto-continue] [--review|--no-review] [--on-limit switch|wait|ask|default]
      \(Brand.cliName) plan critique|review|mark-done|send-back|done|reopen|delete|config|fix-checkpoint <product> ...
      \(Brand.cliName) attention [--json]         (everything blocked, waiting, asking a question, failed-check, ready for review, or alerting)
      \(Brand.cliName) attention --wait [--timeout S] [--json]  (wait until something new needs you, up to S seconds, default 540)
      \(Brand.cliName) reply <session id | product> <answer> [--esc]  (answer an agent's question: a choice number, its words, or text)
      \(Brand.cliName) git status [--json] | git fetch | git sync [<product> | --all] [--stop]
      \(Brand.cliName) pack <product> [--related] [--checkout <name>]
      \(Brand.cliName) agent <product> [--agent claude|codex|opencode|gemini|agy|grok] [--model <name>] [--print]
      \(Brand.cliName) usage [--json]             (AI tool usage and limits on this Mac)
      \(Brand.cliName) agents [--json]            (plan tasks the app's agents are on, why any stopped, usage left, the queue)
      \(Brand.cliName) agents access [<agent> ask|edits|auto|full] [--json]  (what each agent may do without asking in hands-off work)
      \(Brand.cliName) terminal list [<product>] [--json]  (live in-app terminals)
      \(Brand.cliName) terminal tail <session id | product> [--lines N] [--json]  (recent terminal output; the saved log when the app cannot answer)
      \(Brand.cliName) terminal watch <session id | product> [--timeout S] [--json]  (follow output until it waits on you or ends)
      \(Brand.cliName) terminal send <session id | product> <text | --esc | --ctrl-c | --enter>
      \(Brand.cliName) terminal close <session id | product>
      \(Brand.cliName) alerts [--product <product>] [--all] [--json] | alerts ack|snooze <id> [--hours N]
      \(Brand.cliName) mcp [<product>] [--json]   (MCP servers configured on this Mac or in product code)
      \(Brand.cliName) releases <product> [--json] (local and tracked release versions)
      \(Brand.cliName) audit [--product <product>] [--limit N] [--json]  (recent audit log)
      \(Brand.cliName) refresh [<product>]        (ask ForgeDeck to refresh Git, GitHub, and health checks)
      \(Brand.cliName) notes add <text> [--product <product>]  (add a quick note to a product's Issues)
      \(Brand.cliName) request switch <product> <agent>     (continue the product's running task with another agent)
      \(Brand.cliName) request approve <product> [<plan id>] [--skip id,...] [--answer <step>.<n>=<text>]... [--auto-continue] [--review]
      \(Brand.cliName) request start-task <product> [<plan id>] [--agent <name>]
      \(Brand.cliName) request pause|resume|restart <product> [<plan id>]
      \(Brand.cliName) request queue|unqueue <product> [<plan id>]
      \(Brand.cliName) request start-queue [<HH:MM>] | stop-queue
      \(Brand.cliName) request groups <product>=<group>...  (suggest sidebar groups; you accept them in the app)
      \(Brand.cliName) request answer <product> <text>      (type an answer into the product's running task)
      \(Brand.cliName) request agent <product> [--agent <name>]  (start an in-app agent terminal)
      \(Brand.cliName) mcp-server                 (run the ForgeDeck stdio MCP server)
      \(Brand.cliName) ci <product> [--run <id>] [--brief | --fix [--agent <name>] [--print]]
      \(Brand.cliName) links <product> [--json]
      \(Brand.cliName) link <product> --site <local site> [--checkout <name>] [--remove]
      \(Brand.cliName) remote status | list | open <product> | terminals <product>   (the paired Mac: its products, plans, tasks, terminals)
      \(Brand.cliName) remote plan add|new|approve|start|pause|resume|restart <product> …   (plans there; plan new --unattended writes and runs one)
      \(Brand.cliName) remote prompt|send|reply <product> <text> [--terminal <id>]   (start an agent there, type into a running agent, answer it)
      \(Brand.cliName) remote issue <product> <text>   remote secrets push [<product>…] [--keep]   (Touch ID; the host must accept secrets)
      \(Brand.cliName) remote transfer <product> [--include-env]   (copy a product's code folders and record to the paired Mac)
      \(Brand.cliName) remote serve  (Remote Mac: run by a paired Mac over SSH with one request on stdin; this app checks the pairing)
      \(Brand.cliName) help | version

    <product> is a slug from `\(Brand.cliName) list`.

    SECRETS
      Every value lives in the macOS Keychain. `secret list` shows names, fields, and environments, never a value.
      `secret put` reads the value from stdin (or asks without echo at a terminal), so it never sits on a command line
      or in a shell history: `some-cli create-token | \(Brand.cliName) secret put <product> API_TOKEN`. With --fields,
      stdin is NAME=value lines that make one secret with several fields (AWS: AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY).
      An existing name is replaced only with --replace. A production secret is stored for production alone.
      `secret run` starts a program with every secret the product has for the environment (default development),
      without a profile. Its output is always masked: each value (and its base64 form) prints as \(Redactor.mask).
      Production asks for Touch ID or your password at this Mac. The program itself can read the values: run only
      what you would trust with them.

    EXEC
      Starts <program> with the variables its profile grants, and nothing else from the vault.
      The profile lists the programs it may start and the variables it may receive.
      A secret that is not allowed in the chosen environment is denied.
      Production secrets ask for Touch ID or your password at this Mac.
      Values reach the program through its environment, in memory. They are never printed,
      written to a file, or placed on a command line. The program and anything it starts
      can read them: grant only what the program needs.

    THE OVERSEER
      `agents` reads what the app last wrote (it writes when something changes, and at least once a minute while open).
      `request` queues a request in the data folder's inbox; the app checks it and acts within a few seconds, the same
      as pressing the button, and records it in the audit log. --from remote marks a request from a remote session.
      Group suggestions wait in the app for you to accept them.

    ADDING ISSUES
      `issue add` queues the item in the data folder's inbox; \(Brand.name) moves it into the product's Issues list
      within a few seconds while it is open, or when it next starts. The first line of the text is the title, the
      rest (and --notes) the notes. Nothing goes to GitHub.

    ADDING PLANS
      `plan add` checks the plan like one written for \(Brand.name), then queues it in the data folder's inbox;
      \(Brand.name) adds it to the product's Plans, ready to review, within a few seconds while it is open, or when
      it next starts. Nothing runs until the person approves it there. The file is JSON in this form (no plan ID):
    \(PlanInbox.format.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n"))
      --brief is what the person asked for, kept with the plan; without it, the title and summary stand in.

    CHANGING MEMORY
      Memory changes are queued in the data folder's inbox like `issue add`; \(Brand.name) applies them within a few
      seconds while it is open, or when it next starts. Ids are the 8 characters `memory <product>` shows. Every id is
      checked first: if one matches nothing, nothing is queued. Items removed this way can be restored in the Memory tab.

    PROPOSING ENVIRONMENTS
      A repository can propose its environments in .forgedeck/environments.json:
        {"environments": [{"tier": "production", "name": "Production", "domains": ["example.com"],
          "versionURL": "https://example.com/forgedeck-release.json", "healthURL": "https://example.com/health",
          "github": "production", "note": "Deploys from .github/workflows/deploy.yml"}]}
      `env check` shows what \(Brand.name) would add. Nothing is added until you review it in the app.

    SETTING UP RUN
      A repository can propose how it runs on this Mac in .forgedeck/run.json:
        {"commands": [{"label": "Start Dev Server", "kind": "web", "steps": [["npm", "install"], ["npm", "run", "dev"]],
          "url": "http://localhost:5173"}, {"label": "Run Tests", "steps": [["npm", "test"]]}]}
      kind web, desktop, mobile, or site puts it on Play. `run check` shows what \(Brand.name) would save.
      Nothing is saved or run until you review it in the app.

    PLANNING A NEW PROJECT
      For a project started with New Project, the agent plans it in .forgedeck/blueprint.json:
        {"summary": "what it is", "stack": {"name": "Next.js + PostgreSQL", "why": "…", "parts": ["Next.js", "PostgreSQL"]},
         "alternatives": [{"name": "…", "why": "…"}], "structure": [{"path": "app/", "purpose": "…"}],
         "tools": [{"name": "node", "why": "…", "installed": true}], "steps": [{"title": "…", "status": "pending"}],
         "production": {"host": "Vercel", "domain": "app.example.com", "healthPath": "/api/health"},
         "variables": [{"name": "DATABASE_URL", "why": "…", "secret": true, "environments": ["production"]}]}
      Step status is pending, running, done, failed, or skipped. Names only: never a secret value.
      `blueprint check` checks it. Nothing is built until you approve it in the app.

    SUGGESTING SKILLS
      An agent can suggest skills for a product in .forgedeck/skills.json:
        {"skills": [{"name": "skill-name", "repo": "owner/repo", "why": "what it does here"},
          {"name": "plugin-name", "plugin": "plugin-name", "marketplace": "owner/repo", "includes": ["skills", "hooks"]}]}
      A repo entry is a skill folder in a GitHub repository; a marketplace entry is a Claude Code plugin.
      `skills check` checks it. Nothing is installed until you press Install in the app.
      Active skills are named in the agent's prompt when it starts in the product.

    AGENT CONTEXT
      `agent` writes CONTEXT.md for the product (a short brief of it and of each related product
      you linked in \(Brand.name)), then starts the agent in the product's checkout. Claude Code
      also gets each related checkout with --add-dir, so it reads the real files when needed.
      `pack` builds a compressed code pack and a ranked repo map with repomix (needs Node).
      Packs and context files stay in \(Brand.name)'s data folder. No repository is changed.
      --print shows the agent command instead of starting it.

    OUTPUT
      --json prints stable, documented JSON. Secret values never appear in any output.

    EXIT CODES
      0 ok · 1 failed · 2 several products fit (find) · 64 wrong usage · 77 denied
    """

    struct Arguments {
        var positional: [String] = []
        var flags: [String: String] = [:]
        var switches: Set<String> = []
        /// Every value of a flag given more than once, in order. `flags` keeps the last.
        var repeated: [String: [String]] = [:]
        var rest: [String] = []

        init(_ arguments: [String], valueFlags: Set<String>) {
            var index = 0
            while index < arguments.count {
                let argument = arguments[index]
                if argument == "--" {
                    rest = Array(arguments[(index + 1)...])
                    break
                }
                if argument.hasPrefix("--") {
                    let name = String(argument.dropFirst(2))
                    if valueFlags.contains(name), index + 1 < arguments.count {
                        flags[name] = arguments[index + 1]
                        repeated[name, default: []].append(arguments[index + 1])
                        index += 1
                    } else {
                        switches.insert(name)
                    }
                } else {
                    positional.append(argument)
                }
                index += 1
            }
        }
    }

    func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONCoding.encoder()
        return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "{}"
    }

    func loadPortfolio() -> Portfolio? {
        do { return try store.loadPortfolio() } catch {
            io.err("error: \(error)")
            return nil
        }
    }

    func product(_ slug: String?, in portfolio: Portfolio) -> Product? {
        guard let slug, !slug.isEmpty else {
            io.err("error: name a product. Run `\(Brand.cliName) list`.")
            return nil
        }
        guard let product = portfolio.product(slug: slug) else {
            io.err("error: no product \"\(slug)\". Run `\(Brand.cliName) list`.")
            return nil
        }
        return product
    }

    /// Runs one command. `arguments` excludes the program name.
    public func run(_ arguments: [String]) async -> Int32 {
        guard let command = arguments.first else {
            io.out(Self.help)
            return CLIExit.ok
        }
        let args = Arguments(Array(arguments.dropFirst()),
                             valueFlags: ["product", "environment", "profile", "checkout", "terminal", "ssh", "agent", "site", "run", "model", "notes", "kind", "into", "from", "brief", "lines", "hours", "limit", "skip", "focus", "note", "phase", "title", "detail", "on-limit", "offset", "answer", "timeout", "after", "before", "at", "to", "env", "name", "group"])
        switch command {
        case "help", "--help", "-h":
            io.out(Self.help)
            return CLIExit.ok
        case "version", "--version":
            io.out("\(Brand.cliName) \(Self.version)")
            return CLIExit.ok
        case "list": return list(args)
        case "find": return find(args)
        case "status": return status(args)
        case "open": return await open(args)
        case "doctor": return await runDoctor(args)
        case "env": return env(args)
        case "run": return runCheck(args)
        case "product": return productAdd(args)
        case "blueprint": return blueprintCheck(args)
        case "leads": return leads(args)
        case "skills": return skills(args)
        case "actions": return actions(args)
        case "exec": return await execute(args)
        case "secret": return await secret(args)
        case "context": return context(args)
        case "pack": return await pack(args)
        case "agent": return await agent(args)
        case "links": return links(args)
        case "memory": return memory(args)
        case "issue": return issue(args)
        case "plan": return plan(args)
        case "ci": return await ci(args)
        case "usage": return await usage(args)
        case "agents": return agents(args)
        case "request": return request(args)
        case "terminal": return terminal(args)
        case "alerts": return alerts(args)
        case "attention": return await attentionCommand(args)
        case "reply": return reply(args)
        case "git": return gitCommand(args)
        case "mcp": return mcp(args)
        case "releases": return releases(args)
        case "audit": return auditCommand(args)
        case "refresh": return refreshCommand(args)
        case "notes": return notesCommand(args)
        case "mcp-server": return await runMCPServer()
        case "link": return link(args)
        case "remote": return await remoteMac(args)
        default:
            io.err("error: unknown command \"\(command)\". Run `\(Brand.cliName) help`.")
            return CLIExit.usage
        }
    }

    // MARK: list

    public struct ProductRow: Codable, Sendable {
        public var slug: String
        public var name: String
        public var group: String
        public var lifecycle: String
        public var status: String
        public var checkouts: Int
        public var repositories: Int
        public var environments: [String]
        public var demo: Bool
    }

    private func list(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let cache = store.loadCache()
        let rows = portfolio.products.map { product in
            ProductRow(slug: product.slug, name: product.name, group: product.group, lifecycle: product.lifecycle.rawValue,
                       status: ProductStatus.badge(product, cache: cache).label, checkouts: product.checkouts.count,
                       repositories: product.repositories.count, environments: product.environments.map(\.name), demo: product.isDemo)
        }
        if args.switches.contains("json") {
            io.out(json(rows))
        } else if rows.isEmpty {
            io.out("No products yet. Add one in \(Brand.name).")
        } else {
            let width = max(4, rows.map(\.slug.count).max() ?? 4)
            for row in rows {
                io.out("\(row.slug.padding(toLength: width, withPad: " ", startingAt: 0))  \(row.status.padding(toLength: 14, withPad: " ", startingAt: 0))  \(row.name)\(row.demo ? "  (demo)" : "")")
            }
        }
        return CLIExit.ok
    }

    // MARK: find

    public struct FoundRow: Codable, Sendable, Equatable {
        public var number: Int
        public var slug: String
        public var name: String
        public var group: String
        public var folder: String
        public var folders: [String]
    }

    private func find(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let products = ProductFinder.workable(in: portfolio)
        let row = { (product: Product) -> FoundRow in
            let number = (products.firstIndex { $0.id == product.id } ?? 0) + 1
            let folders = product.checkouts.map(\.path)
            return FoundRow(number: number, slug: product.slug, name: product.name, group: product.group,
                            folder: product.primaryCheckout?.path ?? folders.first ?? "", folders: folders)
        }
        let query = args.positional.joined(separator: " ")
        let rows: [FoundRow]
        var exit = CLIExit.ok
        var heading: String?
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            rows = products.map(row)
        } else {
            switch ProductFinder.find(query, in: products) {
            case .one(let product): rows = [row(product)]
            case .several(let matches):
                rows = matches.map(row)
                heading = "\(matches.count) products fit \"\(query)\". Ask which one:"
                exit = CLIExit.ambiguous
            case .none:
                rows = []
                exit = CLIExit.failure
            }
        }
        if args.switches.contains("json") {
            io.out(json(rows))
            return exit
        }
        if rows.isEmpty {
            io.out(query.isEmpty ? "No products with a folder on this Mac. Add one in \(Brand.name)."
                   : "No product fits \"\(query)\". Run `\(Brand.cliName) find` for the list.")
            return exit
        }
        if rows.count == 1, !query.isEmpty, let only = rows.first {
            io.out("\(only.name)  (\(only.slug))")
            for folder in only.folders { io.out("  \(folder)") }
            io.out("Context: `\(Brand.cliName) context \(only.slug) --write`")
            return exit
        }
        if let heading { io.out(heading) }
        var group: String?
        for item in rows {
            if heading == nil, item.group != group {
                if group != nil { io.out("") }
                io.out(item.group.isEmpty ? "Other" : item.group)
                group = item.group
            }
            io.out("\(String(item.number).leftPad(3))  \(item.name)  ·  \(ProductFinder.short(item.folder))")
        }
        return exit
    }

    // MARK: status

    public struct StageRow: Codable, Sendable {
        public var stage: String
        public var title: String
        public var commit: String?
        public var version: String?
        public var evidence: String
        public var source: String
        public var observedAt: Date?
        public var detail: String
        public var problem: String?
        public var demo: Bool
    }

    public struct CheckoutRow: Codable, Sendable {
        public var name: String
        public var path: String
        public var branch: String?
        public var commit: String?
        public var dirty: Bool
        public var summary: String
    }

    public struct StatusReport: Codable, Sendable {
        public var slug: String
        public var name: String
        public var status: String
        public var demo: Bool
        public var checkouts: [CheckoutRow]
        public var stages: [StageRow]
        public var relations: [String]
        public var openIncidents: [String]
    }

    public func statusReport(_ product: Product, cache: ObservationCache, now: Date = .now) -> StatusReport {
        let stages = DriftAnalyzer.chain(product: product, cache: cache, now: now).map {
            StageRow(stage: $0.stage.rawValue, title: $0.title, commit: $0.sha, version: $0.version, evidence: $0.level.rawValue,
                     source: $0.sourceTitle, observedAt: $0.observedAt, detail: $0.detail, problem: $0.problem?.rawValue, demo: $0.isDemo)
        }
        let checkouts = product.checkouts.map { checkout in
            let git = cache.git[checkout.id]
            return CheckoutRow(name: checkout.name, path: checkout.path, branch: git?.branch, commit: git?.headSHA,
                               dirty: git?.isDirty ?? false, summary: git?.summary ?? "not inspected")
        }
        return StatusReport(slug: product.slug, name: product.name, status: ProductStatus.badge(product, cache: cache, now: now).label,
                            demo: product.isDemo, checkouts: checkouts, stages: stages,
                            relations: DriftAnalyzer.relations(product: product, cache: cache, now: now).map(\.sentence),
                            openIncidents: ProductStatus.openIncidents(product, cache: cache, now: now).map(\.title))
    }

    private func status(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        // No product: what is being worked on everywhere, short enough for a phone.
        guard args.positional.first != nil else {
            let work = WorkStatus.make(portfolio: portfolio, overseer: OverseerStatus.read(store.location))
            io.out(args.switches.contains("json") ? json(work) : work.text())
            return CLIExit.ok
        }
        guard let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        let report = statusReport(product, cache: store.loadCache())
        if args.switches.contains("json") {
            io.out(json(report))
            return CLIExit.ok
        }
        io.out("\(report.name) — \(report.status)\(report.demo ? " (demo fixture)" : "")")
        for checkout in report.checkouts { io.out("  checkout  \(checkout.name): \(checkout.summary)") }
        for stage in report.stages {
            let what = stage.version ?? shortSHA(stage.commit)
            let when = stage.observedAt.map { ", seen \(RelativeTime.short($0))" } ?? ""
            io.out("  \(stage.stage.uppercased().padding(toLength: 10, withPad: " ", startingAt: 0)) \(what.padding(toLength: 14, withPad: " ", startingAt: 0)) \(stage.evidence) (\(stage.source)\(when))\(stage.problem.flatMap { ObservationProblem(rawValue: $0)?.title }.map { " — \($0)" } ?? "")")
        }
        for relation in report.relations { io.out("  \(relation)") }
        for incident in report.openIncidents { io.out("  ! \(incident)") }
        return CLIExit.ok
    }

    // MARK: leads

    private func leads(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        let report = LeadsSetup.report(for: product, cache: store.loadCache())
        if args.switches.contains("json") {
            io.out(json(report))
            return CLIExit.ok
        }
        guard !report.isEmpty else {
            io.out("\(product.name) has no metrics source, so no leads come in yet. In \(Brand.name): \(product.name) › Set Up Leads….")
            return CLIExit.failure
        }
        var failing = false
        for source in report {
            io.out("\(source.name) · \(source.environment) · \(source.url)")
            if let problem = source.problem { io.out("  problem: \(problem)"); failing = true }
            io.out("  last checked \(source.lastChecked.map { RelativeTime.short($0) } ?? "never")"
                   + (source.lastSuccess.map { ", last answered \(RelativeTime.short($0))" } ?? ", never answered"))
            if source.lastChecked == nil { failing = true }
            if !source.counters.isEmpty {
                io.out("  24h counters: " + source.counters.sorted { $0.key < $1.key }.map { "\($0.key) \(Int($0.value))" }.joined(separator: ", "))
            }
            if source.leadsEnabled {
                io.out("  leads: \(source.leads24h) in 24h, \(source.leads7d) in 7d"
                       + (source.newestLead.map { ", newest \(source.newestKind ?? "lead") \(RelativeTime.short($0))" } ?? ", none received yet"))
            } else {
                io.out("  leads: off for this source")
            }
        }
        io.out(failing ? "\(Brand.name) is not receiving everything. Fix the problem above; \(Brand.name) checks again on its next refresh (⌘R in the app)."
                       : "\(Brand.name) is receiving from every source.")
        return failing ? CLIExit.failure : CLIExit.ok
    }

    // MARK: open

    private func open(_ args: Arguments) async -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. It has no folder on this Mac.")
            return CLIExit.failure
        }
        var checkout = product.primaryCheckout
        if let name = args.flags["checkout"] {
            checkout = product.checkouts.first { $0.name.lowercased() == name.lowercased() }
            if checkout == nil {
                io.err("error: no checkout \"\(name)\". \(product.name) has: \(product.checkouts.map(\.name).joined(separator: ", "))")
                return CLIExit.failure
            }
        }
        guard let checkout else {
            io.err("error: \(product.name) has no local checkout. Clone it in \(Brand.name) first.")
            return CLIExit.failure
        }
        var bundleID = args.switches.contains("editor") ? portfolio.settings.preferredEditorBundleID : portfolio.settings.preferredTerminalBundleID
        if let name = args.flags["terminal"] {
            guard let match = (KnownApps.terminals + KnownApps.editors).first(where: { $0.name.lowercased().hasPrefix(name.lowercased()) }) else {
                io.err("error: unknown app \"\(name)\". Known: \((KnownApps.terminals + KnownApps.editors).map(\.name).joined(separator: ", "))")
                return CLIExit.usage
            }
            bundleID = match.bundleID
        }
        switch await launcher.openFolder(checkout.path, appBundleID: bundleID) {
        case .opened(let app):
            exec.audit.record(AuditEvent(actor: "cli", action: "open", product: product.slug, detail: "app=\(app) checkout=\(checkout.name)"))
            io.out("Opened \(checkout.name) in \(app).")
            return CLIExit.ok
        case .failed(let reason, let copy):
            io.err("error: \(reason)")
            if let copy { io.err("Run this instead:\n  \(copy)") }
            return CLIExit.failure
        }
    }

    // MARK: doctor

    public struct DoctorRow: Codable, Sendable {
        public var check: String
        public var state: String
        public var detail: String
    }

    private func runDoctor(_ args: Arguments) async -> Int32 {
        var rows: [DoctorRow] = []
        func add(_ step: DoctorStep) { rows.append(DoctorRow(check: step.title, state: step.state.rawValue, detail: step.detail)) }
        var portfolio: Portfolio?
        do {
            let loaded = try store.loadPortfolio()
            portfolio = loaded
            add(DoctorStep("Data", .pass, "\(loaded.products.count) products in \(store.location.directory.path)"))
            let problems = IntegrityChecker.problems(in: loaded)
            add(DoctorStep("Integrity", problems.isEmpty ? .pass : .fail, problems.isEmpty ? "References are sound" : problems.joined(separator: "; ")))
        } catch {
            add(DoctorStep("Data", .fail, String(describing: error)))
        }
        for step in await doctor.toolchain() { add(step) }
        if let portfolio {
            let resolver = exec.credentials
            let references = portfolio.variables.compactMap { variable in variable.credential.map { (variable.key, $0) } }
            let missing = references.filter { !resolver.isAvailable($0.1) }.map(\.0)
            add(DoctorStep("Credentials", missing.isEmpty ? .pass : .fail,
                           missing.isEmpty ? "\(references.count) references, all present" : "Missing from the Keychain: \(missing.joined(separator: ", "))"))
            if let slug = args.flags["product"] {
                guard let product = product(slug, in: portfolio) else { return CLIExit.failure }
                let cache = store.loadCache()
                for checkout in product.checkouts where !product.isDemo {
                    var isDirectory: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: checkout.path, isDirectory: &isDirectory) && isDirectory.boolValue
                    add(DoctorStep("Checkout \(checkout.name)", exists ? .pass : .fail, exists ? checkout.path : "Folder missing: \(checkout.path)"))
                }
                for stage in DriftAnalyzer.chain(product: product, cache: cache) {
                    let state: DoctorStep.State = stage.level >= .reported ? .pass : stage.problem == .notConfigured ? .skipped : .warn
                    add(DoctorStep("Evidence \(stage.stage.rawValue)", state, "\(stage.level.title): \(stage.detail)"))
                }
            }
        }
        if let alias = args.flags["ssh"] {
            // Read-only: resolves the alias, checks known_hosts, and runs `uptime` with strict host key checking.
            for step in await doctor.diagnoseSSH(alias: alias) { add(DoctorStep("SSH \(alias): \(step.title)", step.state, step.detail)) }
        }
        if args.switches.contains("json") {
            io.out(json(rows))
        } else {
            for row in rows {
                let mark = ["pass": "ok  ", "warn": "warn", "fail": "FAIL", "skipped": "skip"][row.state] ?? row.state
                io.out("\(mark)  \(row.check): \(row.detail)")
            }
        }
        return rows.contains { $0.state == "fail" } ? CLIExit.failure : CLIExit.ok
    }

    // MARK: env

    public struct VariableRow: Codable, Sendable {
        public var key: String
        public var state: String
        public var scope: String?
        public var secret: Bool
        public var origin: String?
        public var note: String
    }

    /// Checks the product's .forgedeck/environments.json and prints what the app would offer to add. Changes nothing.
    private func envCheck(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst().first, in: portfolio) else { return CLIExit.failure }
        let files = EnvironmentProposals.read(product)
        guard !files.isEmpty else {
            io.out("No \(EnvironmentProposals.relativePath) in \(product.name)'s folders. Write one there; see `\(Brand.cliName) help`.")
            return CLIExit.ok
        }
        var failed = false
        for file in files {
            if let error = file.error { io.out("\(file.checkoutName): \(error)"); failed = true }
        }
        for proposal in EnvironmentProposals.plan(product, files: files) {
            let label = proposal.existingID == nil ? "new" : "adds to existing"
            io.out("\(proposal.name) (\(proposal.tier?.title ?? proposal.entry.tier), \(label))")
            for problem in proposal.problems { io.out("  problem: \(problem)"); failed = true }
            if proposal.problems.isEmpty && proposal.changes.isEmpty { io.out("  already set up: nothing to add") }
            for change in proposal.changes where proposal.problems.isEmpty { io.out("  + \(change)") }
        }
        io.out(failed ? "Fix the problems above, then run this again." : "Review and add it in \(Brand.name): \(product.name) › Overview › Proposed environments.")
        return failed ? CLIExit.failure : CLIExit.ok
    }

    private func skills(_ args: Arguments) -> Int32 {
        if let first = args.positional.first, ["suggest", "enable", "disable"].contains(first) {
            return skillsAction(first, rest: Array(args.positional.dropFirst()), args: args)
        }
        let checking = args.positional.first == "check"
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst(checking ? 1 : 0).first, in: portfolio) else { return CLIExit.failure }
        if !checking {
            let chosen = (product.agentSkills ?? []).filter { !$0.isDismissed }
            if args.switches.contains("json") {
                struct SkillRow: Encodable { var id: String; var active: Bool; var plugin: Bool; var origin: String; var why: String }
                let rows = chosen.map { SkillRow(id: $0.id, active: $0.isActive, plugin: $0.isPlugin, origin: $0.marketplace ?? $0.repo ?? "installed", why: $0.why) }
                io.out(json(rows))
                return CLIExit.ok
            }
            if chosen.isEmpty { io.out("No skills chosen for \(product.name).") }
            for skill in chosen {
                let origin = skill.marketplace.map { "plugin from \($0)" } ?? skill.repo ?? "installed"
                io.out("\(skill.id) (\(origin)\(skill.isActive ? ", active" : ""))\(skill.why.isEmpty ? "" : ": \(skill.why)")")
            }
            return CLIExit.ok
        }
        let file = SkillSuggestions.read(product)
        guard !file.entries.isEmpty || !file.errors.isEmpty else {
            io.out("No \(SkillSuggestions.relativePath) in \(product.name)'s folders. Write one there; see `\(Brand.cliName) help`.")
            return CLIExit.ok
        }
        var failed = !file.errors.isEmpty
        for error in file.errors { io.out(error) }
        let known = Dictionary((product.agentSkills ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in file.entries {
            let suggestion = SkillSuggestions.check(entry)
            let state = known[entry.name].map { $0.isDismissed ? "turned down before: remove it" : "already chosen" } ?? "new"
            io.out("\(entry.name): \(entry.isPlugin ? "plugin" : "skill"), \(entry.origin) (\(state))")
            if let why = entry.why, !why.isEmpty { io.out("  \(why)") }
            if suggestion.runsCode { io.out("  note: includes hooks or an MCP server, which run in every session") }
            for problem in suggestion.problems { io.out("  problem: \(problem)"); failed = true }
        }
        io.out(failed ? "Fix the problems above, then run this again." : "Install them in \(Brand.name): \(product.name) › Development › Skills.")
        return failed ? CLIExit.failure : CLIExit.ok
    }

    private func blueprintCheck(_ args: Arguments) -> Int32 {
        guard args.positional.first == "check" else {
            io.err("usage: \(Brand.cliName) blueprint check <product>")
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst().first, in: portfolio) else { return CLIExit.failure }
        guard let file = BlueprintCheck.read(product) else {
            io.out("No \(BlueprintCheck.relativePath) in \(product.name)'s folder. Write one there; see `\(Brand.cliName) help`.")
            return CLIExit.ok
        }
        if let blueprint = file.blueprint {
            io.out("Recommends \(blueprint.stack.name)\((blueprint.alternatives ?? []).isEmpty ? "" : ", with \(blueprint.alternatives!.count) alternative\(blueprint.alternatives!.count == 1 ? "" : "s")")")
            let counts = blueprint.stepCounts
            io.out("\(counts.total) step\(counts.total == 1 ? "" : "s"): \(counts.done) done, \(counts.failed) failed")
            if let production = blueprint.productionLine { io.out("Production plan: \(production) (planned)") }
            if let variables = blueprint.variables, !variables.isEmpty { io.out("Variables: " + variables.map(\.name).joined(separator: ", ")) }
        }
        for problem in file.problems { io.out("problem: \(problem)") }
        for warning in file.warnings { io.out("note: \(warning)") }
        io.out(file.problems.isEmpty ? "Review it in \(Brand.name): \(product.name) › Overview › Project setup." : "Fix the problems above, then run this again.")
        return file.problems.isEmpty ? CLIExit.ok : CLIExit.failure
    }

    private func runCheck(_ args: Arguments) -> Int32 {
        guard args.positional.first == "check" else {
            io.err("usage: \(Brand.cliName) run check <product>")
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst().first, in: portfolio) else { return CLIExit.failure }
        let files = RunSetup.read(product)
        guard !files.isEmpty else {
            io.out("No \(RunSetup.relativePath) in \(product.name)'s folders. Write one there; see `\(Brand.cliName) help`.")
            return CLIExit.ok
        }
        var failed = false
        for file in files {
            if let error = file.error { io.out("\(file.checkoutName): \(error)"); failed = true }
        }
        for proposal in RunSetup.plan(product, files: files) {
            let recipe = proposal.recipe
            let state = proposal.existingID == nil ? "new" : proposal.changes ? "replaces the saved one" : "already saved"
            io.out("\(recipe.label) (\(recipe.play.map { "Play: \($0.title)" } ?? "action"), \(state))")
            if recipe.executor == .openURL { io.out("  opens \(recipe.url ?? "")") }
            for step in proposal.problems.isEmpty ? recipe.steps : [] where recipe.executor == .local { io.out("  $ \(step.joined(separator: " "))") }
            for problem in proposal.problems { io.out("  problem: \(problem)"); failed = true }
            for warning in proposal.warnings { io.out("  note: \(warning)") }
        }
        io.out(failed ? "Fix the problems above, then run this again." : "Review it in \(Brand.name): \(product.name) › Play menu › Review Run Setup….")
        return failed ? CLIExit.failure : CLIExit.ok
    }

    private func env(_ args: Arguments) -> Int32 {
        if args.positional.first == "check" { return envCheck(args) }
        guard args.positional.first == "list" else {
            io.err("usage: \(Brand.cliName) env list <product> --environment <name> [--profile <name>] [--json]\n       \(Brand.cliName) env check <product>")
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst().first, in: portfolio) else { return CLIExit.failure }
        guard let name = args.flags["environment"] else {
            io.err("error: add --environment <name>. \(product.name) has: \(product.environments.map(\.name).joined(separator: ", "))")
            return CLIExit.usage
        }
        guard let environment = ExecService.environment(named: name, in: product) else {
            io.err("error: \(product.name) has no environment \"\(name)\".")
            return CLIExit.failure
        }
        var profile: TerminalProfile?
        if let profileName = args.flags["profile"] {
            profile = product.profiles.first { $0.name.lowercased() == profileName.lowercased() }
            guard profile != nil else {
                io.err("error: \(product.name) has no profile \"\(profileName)\". Profiles: \(product.profiles.map(\.name).joined(separator: ", "))")
                return CLIExit.failure
            }
        }
        let context = ResolutionContext(product: product, environment: environment, profile: profile,
                                        allowlist: profile.map { Set($0.variableAllowlist) })
        // Names, scopes, and states only. A value is never part of this output, secret or not.
        let rows = VariableResolver.resolve(portfolio.variables, context: context).map {
            VariableRow(key: $0.key, state: $0.state.rawValue, scope: $0.winner?.scope.title, secret: $0.isSecret,
                        origin: $0.winner?.credential?.origin.title, note: $0.note)
        }
        if args.switches.contains("json") {
            io.out(json(rows))
        } else if rows.isEmpty {
            io.out("No variables are defined for \(product.name) in \(environment.name).")
        } else {
            let width = rows.map(\.key.count).max() ?? 8
            for row in rows {
                io.out("\(row.key.padding(toLength: width, withPad: " ", startingAt: 0))  \(row.state.padding(toLength: 11, withPad: " ", startingAt: 0))  \(row.secret ? "secret" : "plain ")  \(row.note)")
            }
        }
        return CLIExit.ok
    }

    // MARK: actions

    public struct ActionRow: Codable, Sendable {
        public var label: String
        public var executor: String
        public var program: String
        public var safety: String
        public var approved: Bool
        public var environment: String?
        public var variables: [String]
    }

    private func actions(_ args: Arguments) -> Int32 {
        if args.positional.first == "run" { return actionsRun(args) }
        guard args.positional.first == "list" else {
            io.err("usage: \(Brand.cliName) actions list <product> [--json]\n       \(Brand.cliName) actions run <product> <label>")
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio(), let product = product(args.positional.dropFirst().first, in: portfolio) else { return CLIExit.failure }
        // The program name only: arguments can hold anything a user typed.
        let rows = product.recipes.map { recipe in
            ActionRow(label: recipe.label, executor: recipe.executor.rawValue,
                      program: recipe.executor == .openURL ? "open link" : (recipe.executable as NSString).lastPathComponent,
                      safety: recipe.safety.rawValue, approved: recipe.isApproved,
                      environment: product.environment(id: recipe.environmentID)?.name, variables: recipe.variableKeys)
        }
        if args.switches.contains("json") {
            io.out(json(rows))
        } else if rows.isEmpty {
            io.out("\(product.name) has no actions.")
        } else {
            for row in rows {
                io.out("\(row.approved ? "approved " : "suggested")  \(row.safety.padding(toLength: 18, withPad: " ", startingAt: 0))  \(row.label)")
            }
        }
        return CLIExit.ok
    }

    // MARK: exec

    private func execute(_ args: Arguments) async -> Int32 {
        guard let slug = args.flags["product"], let environment = args.flags["environment"], let profile = args.flags["profile"], !args.rest.isEmpty else {
            io.err("usage: \(Brand.cliName) exec --product <product> --environment <name> --profile <name> -- <program> [args...]")
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let plan: ExecPlan
        do {
            plan = try await exec.plan(ExecRequest(productSlug: slug, environmentName: environment, profileName: profile, command: args.rest),
                                       portfolio: portfolio)
        } catch let denial as ExecDenial {
            io.err("denied: \(denial)")
            return CLIExit.denied
        } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
        // Names only, on stderr, so the program's own stdout stays clean.
        if !plan.grantedKeys.isEmpty {
            io.err("\(Brand.cliName): \(plan.executable.lastPathComponent) receives \(plan.grantedKeys.joined(separator: ", ")) (\(plan.environmentName))")
        }
        let code = await spawn(plan, args.switches.contains("redact") || isatty(STDOUT_FILENO) == 0)
        exec.audit.record(AuditEvent(actor: "cli", action: "exec.finished", product: plan.product.slug, environment: plan.environmentName,
                                     detail: "program=\(plan.executable.lastPathComponent) exit=\(code)", outcome: code == 0 ? "ok" : "failed"))
        return code
    }

    // MARK: context

    private var contextLocation: ContextLocation { ContextLocation(store: store.location) }

    /// The newest failed deploy run (else the newest failed run): its failing log, or the fix brief with --brief.
    private func ci(_ args: Arguments) async -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        guard let repo = product.repositories.first(where: { $0.provider == "github" && !$0.owner.isEmpty }) else {
            io.err("error: \(CIError.noRepository)")
            return CLIExit.failure
        }
        do {
            let source = GHActionsSource()
            let runs = try await source.runs(repository: repo.fullName)
            let wanted = args.flags["run"].flatMap(Int.init)
            guard let run = wanted.flatMap({ id in runs.first { $0.id == id } }) ?? CILogDigest.pick(runs) else { throw CIError.noFailedRun }
            let report = try await source.report(repository: repo.fullName, run: run)
            let checkout = product.checkouts.first { $0.repositoryID == repo.id } ?? product.primaryCheckout
            if args.switches.contains("fix") {
                guard let checkout, !product.isDemo else {
                    io.err("error: \(product.name) has no local checkout to fix it in.")
                    return CLIExit.failure
                }
                let name = args.flags["agent"] ?? portfolio.agentProgram(for: product)
                guard AgentPrograms.known.contains(name), let program = ExecutableLocator.find(name, environment: [:]) else {
                    io.err("error: \(name) is not installed.")
                    return CLIExit.failure
                }
                let cache = store.loadCache()
                let brief = try CIFixPrompt.write(report, product: product, checkout: checkout, git: cache.git[checkout.id], location: contextLocation)
                let bundle = try AgentContextBundle.write(for: product, checkout: checkout, portfolio: portfolio, cache: cache, location: contextLocation, mcp: MCPInventory.info(for: product))
                let command = CIFixPrompt.command(program: program, bundle: bundle, brief: brief, run: run, model: args.flags["model"] ?? portfolio.agentModel(for: product, program: name))
                if args.switches.contains("print") {
                    io.out(TerminalLauncher.copyCommand(directory: checkout.path, command: command))
                    return CLIExit.ok
                }
                exec.audit.record(AuditEvent(actor: "cli", action: "ci.fix", product: product.slug, detail: "run=\(run.id) agent=\(name)"))
                guard FileManager.default.changeCurrentDirectoryPath(checkout.path) else {
                    io.err("error: cannot enter \(checkout.path)")
                    return CLIExit.failure
                }
                let argv = command.map { strdup($0) } + [nil]
                execv(program.path, argv)
                io.err("error: could not start \(name)")
                return CLIExit.failure
            }
            if args.switches.contains("brief") {
                io.out(CIFixPrompt.brief(report, product: product, checkout: checkout, git: checkout.flatMap { store.loadCache().git[$0.id] }))
            } else {
                io.out("\(run.workflow) · \(run.conclusion) · \(run.branch) \(shortSHA(run.sha)) · \(run.url)")
                for job in report.failedJobs { io.out("failed: \(job.name)\(job.failedSteps.isEmpty ? "" : " › \(job.failedSteps.joined(separator: ", "))")") }
                io.out("")
                io.out(report.excerpt)
            }
            return CLIExit.ok
        } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
    }

    /// AI tool usage from the logs those tools keep on this Mac. Numbers only.
    private func usage(_ args: Arguments) async -> Int32 {
        async let codex = CodexLimitCheck.check()
        async let agy = AgyLimitCheck.check()
        async let grok = GrokLimitCheck.check()
        let tools = AIUsageReader.all(codexChecked: await codex, agyChecked: await agy, grokChecked: await grok)
        if args.switches.contains("json") {
            struct WindowRow: Encodable { var name: String; var usedPercent: Double; var remainingPercent: Double; var resetsAt: Date; var hasReset: Bool }
            struct UsageRow: Encodable { var tool: String; var plan: String?; var windows: [WindowRow]; var todayTokens: Int; var costToday: Double?; var lastActivity: Date?; var status: String? }
            let rows = tools.map { tool in
                UsageRow(tool: tool.tool, plan: tool.plan,
                         windows: tool.windows.map { WindowRow(name: $0.name, usedPercent: $0.usedPercent, remainingPercent: max(0, 100 - $0.usedPercent), resetsAt: $0.resetsAt, hasReset: $0.hasReset()) },
                         todayTokens: tool.today.fresh, costToday: tool.costToday, lastActivity: tool.lastActivity, status: tool.status)
            }
            io.out(json(rows))
            return CLIExit.ok
        }
        guard !tools.isEmpty else {
            io.out("No Claude Code, Codex, OpenCode, agy, or Grok usage was found on this Mac.")
            return CLIExit.ok
        }
        for tool in tools {
            io.out("\(tool.tool)\(tool.plan.map { " (\($0))" } ?? "") · \(tool.source == .reportedByTool ? "limits reported by the tool" : "counted from local logs")")
            if let status = tool.status { io.out("  \(status)") }
            for window in tool.windows {
                if window.hasReset() {
                    io.out("  \(window.name): reset \(RelativeTime.short(window.resetsAt)) (was \(Int(window.usedPercent))% used when last seen \(RelativeTime.short(window.observedAt)))")
                } else {
                    io.out("  \(window.name): \(Int(window.usedPercent))% used, \(Int(100 - window.usedPercent))% left, resets \(RelativeTime.short(window.resetsAt))"
                           + (window.isExpiringUnused() ? "  ← use it: unused usage resets soon" : ""))
                }
            }
            guard tool.countsTokens else { continue }
            if let block = tool.block, let end = tool.blockEnd {
                io.out("  This 5-hour block: \(TokenFormat.short(block.fresh)) tokens\(tool.largestBlock.map { " (\(Int(Double(block.fresh) / Double(max(1, $0)) * 100))% of your largest block)" } ?? ""), ends \(RelativeTime.short(end))")
            }
            io.out("  Today: \(TokenFormat.short(tool.today.fresh)) tokens + \(TokenFormat.short(tool.today.cacheRead)) cache reads\(tool.costToday.map { String(format: ", $%.2f est.", $0) } ?? "")")
            for model in tool.byModel.prefix(3) { io.out("    \(model.model): \(TokenFormat.short(model.tokens.fresh))") }
            io.out("  Last 7 days: " + tool.daily.map { $0.map(TokenFormat.short) ?? "—" }.joined(separator: " "))
            if let last = tool.lastActivity { io.out("  Last activity: \(RelativeTime.short(last))") }
        }
        return CLIExit.ok
    }

    public struct LinkRow: Codable, Sendable {
        public var site: String
        public var path: String
        public var checkout: String
        public var state: String
        public var tracked: Bool
    }

    public struct IssueRow: Codable, Sendable {
        /// nil for a GitHub issue that is not in the list yet.
        public var id: UUID?
        public var title: String
        public var notes: String
        /// queued, open, done, or github (open on GitHub, not in the list yet).
        public var state: String
        public var createdAt: Date
        public var githubURL: String?
        public var number: Int? = nil
        public var repository: String? = nil
    }

    /// `issue add` queues an item for the app; `issue list` shows the list and anything still queued.
    private func agents(_ args: Arguments) -> Int32 {
        if args.positional.first == "access" { return agentAccess(args) }
        guard let status = OverseerStatus.read(store.location) else {
            io.out("No agent status yet. \(Brand.name) writes it while it is open.")
            return CLIExit.ok
        }
        io.out(args.switches.contains("json") ? json(status) : status.text())
        return CLIExit.ok
    }

    private func request(_ args: Arguments) -> Int32 {
        var positional = args.positional
        let source = args.flags["from"] == "remote" ? "remote" : "cli"
        if let extended = extendedRequest(args, source: source) { return extended }
        let usage = """
        usage: \(Brand.cliName) request switch <product> <agent>
               \(Brand.cliName) request approve <product> [<plan id>] [--skip id,...] [--answer <step>.<n>=<text>]... [--auto-continue] [--review]
               \(Brand.cliName) request start-task <product> [<plan id>] [--agent <name>]
               \(Brand.cliName) request pause|resume|restart <product> [<plan id>]
               \(Brand.cliName) request queue|unqueue <product> [<plan id>]
               \(Brand.cliName) request start-queue [<HH:MM>] | stop-queue
               \(Brand.cliName) request groups <product>=<group>...
               \(Brand.cliName) request answer <product> <text>
               \(Brand.cliName) request agent <product> [--agent <name>]
        """
        guard let kind = positional.first.flatMap(OverseerInbox.Kind.init(rawValue:)) else {
            io.err(usage)
            return CLIExit.usage
        }
        positional.removeFirst()
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        var request = OverseerInbox.Request(kind: kind, source: source)
        switch kind {
        case .switchAgent, .queue, .answer:
            guard let product = product(positional.first, in: portfolio) else { return CLIExit.failure }
            guard !product.isDemo else {
                io.err("error: \(product.name) is a demo product.")
                return CLIExit.failure
            }
            request.product = product.slug
            let rest = Array(positional.dropFirst())
            if kind == .switchAgent { request.agent = rest.first }
            if kind == .answer {
                var text = rest.joined(separator: " ")
                if text == "-" { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
                request.text = text
            }
            if kind == .queue, let prefix = rest.first?.lowercased() {
                let matches = (product.plans ?? []).filter { $0.id.uuidString.lowercased().hasPrefix(prefix) }
                guard matches.count == 1 else {
                    io.err("error: \(matches.isEmpty ? "no" : "more than one") plan of \(product.name) has an id starting \(prefix).")
                    return CLIExit.failure
                }
                request.plan = matches[0].id
            }
        case .startQueue:
            if let time = positional.first {
                let parts = time.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
                    io.err("error: give the time as HH:MM, like 23:00.")
                    return CLIExit.usage
                }
                request.at = OverseerQueue.next(hour: parts[0], minute: parts[1], after: .now)
            }
        case .groups:
            var groups: [String: String] = [:]
            for pair in positional {
                guard let eq = pair.firstIndex(of: "="), let product = self.product(String(pair[..<eq]), in: portfolio) else {
                    io.err("error: \"\(pair)\" is not <product>=<group>.")
                    return CLIExit.usage
                }
                groups[product.slug] = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            request.groups = groups
        }
        if let problem = request.problem {
            io.err("error: " + problem)
            return CLIExit.usage
        }
        // Try synchronous IPC first when ForgeDeck.app is running so the caller gets an immediate result.
        if let liveResult = tryLiveOverseerRequest(request) { return liveResult }
        do { try OverseerInbox.add(request, location: store.location) } catch {
            io.err("error: could not queue the request: \(error)")
            return CLIExit.failure
        }
        exec.audit.record(AuditEvent(actor: "cli", action: "overseer.request", product: request.product, detail: "kind=\(kind.rawValue) source=\(source)"))
        io.out("Queued. \(Brand.name) acts on it within a few seconds while it is open, or when it next starts.")
        return CLIExit.ok
    }

    private func issue(_ args: Arguments) -> Int32 {
        var positional = args.positional
        if let first = positional.first, ["done", "reopen", "plan"].contains(first) {
            return issueAction(first, rest: Array(positional.dropFirst()), args: args)
        }
        let action = ["add", "list"].contains(positional.first ?? "") ? positional.removeFirst() : "list"
        guard let portfolio = loadPortfolio(), let product = product(positional.first, in: portfolio) else { return CLIExit.failure }
        let queued = IssueInbox.pending(store.location).items.filter { $0.entry.productID == product.id }.map(\.entry.issue)
        if action == "list" {
            let saved = ProductIssues.sorted(product.issues ?? []).filter { args.switches.contains("all") || !$0.isDone }
            let github = ProductIssues.githubIssues(product, cache: store.loadCache())
            let rows = queued.map { IssueRow(id: $0.id, title: $0.title, notes: $0.notes, state: "queued", createdAt: $0.createdAt, githubURL: nil) }
                + saved.map { IssueRow(id: $0.id, title: $0.title, notes: $0.notes, state: $0.isDone ? "done" : "open", createdAt: $0.createdAt, githubURL: $0.githubURL) }
                + github.map { IssueRow(id: nil, title: $0.issue.title, notes: $0.issue.body, state: "github", createdAt: $0.issue.createdAt,
                                        githubURL: $0.issue.url, number: $0.issue.number, repository: $0.repositoryName) }
            if args.switches.contains("json") {
                io.out(json(rows))
            } else if rows.isEmpty {
                io.out("No open items in \(product.name)'s Issues or on GitHub.")
            } else {
                for row in rows {
                    let id = row.id.map { "  [\(String($0.uuidString.prefix(8)).lowercased())]" } ?? ""
                    io.out("\(row.state.padding(toLength: 6, withPad: " ", startingAt: 0))  \(row.title)" + (row.number.map { "  (\(row.repository ?? "")#\($0))" } ?? "") + id)
                }
            }
            return CLIExit.ok
        }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. Its issues are a fixture.")
            return CLIExit.failure
        }
        var text = positional.dropFirst().joined(separator: " ")
        if text == "-" { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        if let notes = args.flags["notes"], !notes.isEmpty { text += "\n" + notes }
        guard let issue = ProductIssues.make(from: text) else {
            io.err("usage: \(Brand.cliName) issue add <product> <text> [--notes <text>]")
            return CLIExit.usage
        }
        if queued.contains(where: { $0.title.caseInsensitiveCompare(issue.title) == .orderedSame })
            || (product.issues ?? []).contains(where: { !$0.isDone && $0.title.caseInsensitiveCompare(issue.title) == .orderedSame }) {
            io.err("\(product.name) already has an open item \u{201C}\(issue.title)\u{201D}. Nothing was added.")
            return CLIExit.failure
        }
        do {
            try IssueInbox.add(issue, to: product, location: store.location)
        } catch {
            io.err("error: could not queue the item: \(error.localizedDescription)")
            return CLIExit.failure
        }
        exec.audit.record(AuditEvent(actor: "cli", action: "issue.add", product: product.slug))
        if args.switches.contains("json") {
            io.out(json(IssueRow(id: issue.id, title: issue.title, notes: issue.notes, state: "queued", createdAt: issue.createdAt, githubURL: nil)))
        } else {
            io.out("Added \u{201C}\(issue.title)\u{201D} to \(product.name)'s Issues.")
            io.err("\(Brand.name) puts it in the list within a few seconds while it is open, or when it next starts.")
        }
        return CLIExit.ok
    }

    private struct PlanRow: Encodable {
        var id: UUID
        var name: String
        var state: String
        var done: Int
        var steps: Int
        var createdAt: Date
        var shortID: String
        var autoContinue: Bool
        /// Files the plan names that are not in the checkout. Omitted when none.
        var missingInputs: [String]?

        init(id: UUID, name: String, state: String, done: Int, steps: Int, createdAt: Date, autoContinue: Bool = false, missingInputs: [String] = []) {
            self.id = id
            self.name = name
            self.state = state
            self.done = done
            self.steps = steps
            self.createdAt = createdAt
            shortID = String(id.uuidString.prefix(8)).lowercased()
            self.autoContinue = autoContinue
            self.missingInputs = missingInputs.isEmpty ? nil : missingInputs
        }
    }

    /// Plans from the terminal: `add` queues one for the app, the only writer of portfolio.json; `check` only checks.
    private func plan(_ args: Arguments) -> Int32 {
        var positional = args.positional
        if let first = positional.first, ["show", "start", "step", "critique", "review", "mark-done", "send-back", "done", "reopen", "delete", "config", "fix-checkpoint"].contains(first) {
            return planExtended(first, rest: Array(positional.dropFirst()), args: args)
        }
        if args.switches.contains("all"), (positional.first == "list" || positional.isEmpty) {
            return planListAll(args)
        }
        let action = ["add", "check", "list"].contains(positional.first ?? "") ? positional.removeFirst() : "list"
        guard let portfolio = loadPortfolio(), let product = product(positional.first, in: portfolio) else { return CLIExit.failure }
        positional.removeFirst()
        let queued = PlanInbox.pending(store.location).items.filter { $0.entry.productID == product.id }.map(\.entry.plan)
        if action == "list" {
            let rows = queued.map { PlanRow(id: $0.id, name: $0.name, state: "queued", done: 0, steps: $0.chosenSteps.count, createdAt: $0.createdAt) }
                + (product.plans ?? []).map { plan in
                    let state = switch plan.phase {
                    case .planning: "planning"
                    case .ready: "ready to review"
                    case .executing: "building"
                    case .done: "done"
                    }
                    let missing = plan.phase == .ready || plan.phase == .executing
                        ? PlanInputs.missing(in: plan, root: product.primaryCheckout?.path) : []
                    return PlanRow(id: plan.id, name: plan.name, state: state, done: plan.progress.done, steps: plan.progress.total,
                                   createdAt: plan.createdAt, autoContinue: plan.autoContinue == true, missingInputs: missing)
                }
            if args.switches.contains("json") {
                io.out(json(rows))
            } else if rows.isEmpty {
                io.out("\(product.name) has no plans yet.")
            } else {
                for row in rows {
                    let auto = row.autoContinue ? " · auto" : ""
                    io.out("\(row.state.padding(toLength: 15, withPad: " ", startingAt: 0))  \(row.shortID)  \(row.name)  (\(row.done) of \(row.steps) steps\(auto))")
                    if let missing = row.missingInputs { io.out("                 ! missing: " + missing.joined(separator: ", ")) }
                }
            }
            return CLIExit.ok
        }
        let usage = "usage: \(Brand.cliName) plan \(action) <product> <file | ->" + (action == "add" ? " [--brief <text>] [--agent <name>]" : "")
        guard let source = positional.first else {
            io.err(usage)
            return CLIExit.usage
        }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. Its plans are a fixture.")
            return CLIExit.failure
        }
        guard !product.checkouts.isEmpty else {
            io.err("error: \(product.name) has no local folder. A plan's tasks run in one; add it in \(Brand.name) first.")
            return CLIExit.failure
        }
        let data = source == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: source)))
        guard let data else {
            io.err("error: could not read \(source).")
            return CLIExit.failure
        }
        // An agent running inside Claude Code need not say which agent it is.
        let agent = args.flags["agent"] ?? (ProcessInfo.processInfo.environment["CLAUDECODE"] == "1" ? "claude" : nil)
        if let agent, AgentCatalog.spec(agent) == nil {
            io.err("error: --agent is one of \(AgentCatalog.all.map(\.program).joined(separator: ", ")).")
            return CLIExit.usage
        }
        let made: FeaturePlan
        switch PlanInbox.make(json: data, brief: args.flags["brief"], agent: agent) {
        case .failure(let refusal):
            io.err("The plan cannot be used yet. Fix these and run it again:")
            for problem in refusal.problems { io.err("- " + problem) }
            return CLIExit.failure
        case .success(let plan):
            made = plan
        }
        if let same = PlanInbox.repeated(made, product: product, queued: queued) {
            io.err("\(product.name) already has a plan \u{201C}\(same.name)\u{201D} that is not done. Nothing was added; "
                   + "give this one another title, or change that plan in \(Brand.name).")
            return CLIExit.failure
        }
        let missing = PlanInputs.missing(in: made, root: product.primaryCheckout?.path)
        if !missing.isEmpty { io.err("warning: " + PlanInputs.message(missing, plan: made.name)) }
        if action == "check" {
            io.out("The plan is usable: \u{201C}\(made.name)\u{201D}, \(made.steps.count) step\(made.steps.count == 1 ? "" : "s"). Nothing was queued.")
            return CLIExit.ok
        }
        do {
            try PlanInbox.add(made, to: product, location: store.location)
        } catch {
            io.err("error: could not queue the plan: \(error.localizedDescription)")
            return CLIExit.failure
        }
        exec.audit.record(AuditEvent(actor: "cli", action: "plan.add", product: product.slug, detail: "steps=\(made.steps.count)"))
        if args.switches.contains("json") {
            io.out(json(PlanRow(id: made.id, name: made.name, state: "queued", done: 0, steps: made.steps.count, createdAt: made.createdAt,
                                missingInputs: missing)))
        } else {
            io.out("Added the plan \u{201C}\(made.name)\u{201D} (\(made.steps.count) step\(made.steps.count == 1 ? "" : "s")) to \(product.name)'s Plans, ready to review.")
            io.err("\(Brand.name) shows it under \(product.name) › Plans within a few seconds while it is open, or when it next starts. "
                   + "Nothing is built until the person approves it there.")
        }
        return CLIExit.ok
    }

    private struct MemoryRow: Encodable {
        var id: String
        var uuid: UUID
        var kind: String
        var text: String
        var addedBy: String?
        var createdAt: Date
    }

    private struct MemoryChangeReport: Encodable {
        var queued: Bool
        var removed: [String]
        var edited: [String]
        var added: [String]
        var leftOut: Int
    }

    /// The product's memory, and changes to it. Changes are queued for the app, the only writer of portfolio.json.
    private func memory(_ args: Arguments) -> Int32 {
        var positional = args.positional
        let actions = ["list", "add", "edit", "remove", "merge", "apply"]
        // `memory add <product>` and `memory <product> add` both work.
        var action = "list"
        if actions.contains(positional.first ?? "") {
            action = positional.removeFirst()
        } else if positional.count > 1, actions.contains(positional[1]) {
            action = positional.remove(at: 1)
        }
        guard let portfolio = loadPortfolio(), let product = product(positional.first, in: portfolio) else { return CLIExit.failure }
        positional.removeFirst()
        let notes = ProductMemory.sorted(product.memory ?? [])
        let queued = MemoryInbox.pending(store.location).items.filter { $0.entry.productID == product.id }
        if action == "list" {
            if args.switches.contains("json") {
                io.out(json(notes.map { MemoryRow(id: ProductMemory.shortID($0), uuid: $0.id, kind: $0.kind.rawValue, text: $0.text, addedBy: $0.addedBy, createdAt: $0.createdAt) }))
                return CLIExit.ok
            }
            if notes.isEmpty { io.out("No memory saved for \(product.name) yet.") }
            for note in notes {
                io.out("\(note.kind.title.padding(toLength: 5, withPad: " ", startingAt: 0))  \(ProductMemory.shortID(note))  \(note.text)")
            }
            if !queued.isEmpty { io.err("\(queued.count) change\(queued.count == 1 ? "" : "s") waiting for \(Brand.name) to apply.") }
            io.err("\(notes.count) of \(ProductMemory.maxItems) items. Change them with `\(Brand.cliName) memory add|edit|remove|merge \(product.slug) …`; see `\(Brand.cliName) help`.")
            return CLIExit.ok
        }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. Its memory is a fixture.")
            return CLIExit.failure
        }
        let kind = args.flags["kind"]
        if let kind, ProductMemory.kind(kind) == nil {
            io.err("error: --kind is rule or note.")
            return CLIExit.usage
        }
        let change: ProductMemory.Change
        switch action {
        case "add":
            var text = positional.joined(separator: " ")
            if text == "-" { text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
            guard !ProductMemory.clean(text).isEmpty else {
                io.err("usage: \(Brand.cliName) memory add <product> <text> [--kind rule|note]")
                return CLIExit.usage
            }
            change = ProductMemory.Change(add: [ProductMemory.Entry(text: text, kind: kind ?? "note")])
        case "edit":
            guard let id = positional.first else {
                io.err("usage: \(Brand.cliName) memory edit <product> <id> [<text>] [--kind rule|note]")
                return CLIExit.usage
            }
            let text = positional.dropFirst().joined(separator: " ")
            guard !text.isEmpty || kind != nil else {
                io.err("error: give new text, --kind, or both.")
                return CLIExit.usage
            }
            change = ProductMemory.Change(edit: [ProductMemory.Edit(id: id, text: text.isEmpty ? nil : text, kind: kind)])
        case "remove":
            guard !positional.isEmpty else {
                io.err("usage: \(Brand.cliName) memory remove <product> <id>...")
                return CLIExit.usage
            }
            change = ProductMemory.Change(remove: positional)
        case "merge":
            guard positional.count >= 2, let into = args.flags["into"], !ProductMemory.clean(into).isEmpty else {
                io.err("usage: \(Brand.cliName) memory merge <product> <id> <id>... --into <text> [--kind rule|note]")
                return CLIExit.usage
            }
            // The merged item keeps the kind of the items it replaces: a rule if any of them is one.
            let replaced = positional.compactMap { ProductMemory.find($0, in: notes) }
            let mergedKind = kind ?? (replaced.contains { $0.kind == .rule } ? "rule" : "note")
            change = ProductMemory.Change(add: [ProductMemory.Entry(text: into, kind: mergedKind)], remove: positional)
        default:
            guard let source = positional.first else {
                io.err("usage: \(Brand.cliName) memory apply <product> <file | ->")
                return CLIExit.usage
            }
            let data = source == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: source)))
            guard let data, let parsed = ProductMemory.parse(data) else {
                io.err("error: expected JSON like {\"add\": [{\"kind\": \"rule\", \"text\": \"…\"}], \"edit\": [{\"id\": \"a1b2c3d4\", \"text\": \"…\"}], \"remove\": [\"e5f6a7b8\"]}.")
                return CLIExit.usage
            }
            change = parsed
        }
        // Checked against the memory as it is now, so a mistyped id queues nothing.
        let preview = ProductMemory.apply(change, to: notes, by: "cli")
        guard preview.unknownIDs.isEmpty else {
            io.err("error: no single item has the id \(preview.unknownIDs.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")). "
                   + "Run `\(Brand.cliName) memory \(product.slug)` for the ids. Nothing was changed.")
            return CLIExit.failure
        }
        guard preview.changed else {
            io.err(preview.leftOut > 0 ? "error: \(product.name)'s memory is full (\(ProductMemory.maxItems) items). Merge or remove some first."
                                       : "Nothing to change: \(product.name)'s memory already says that.")
            return preview.leftOut > 0 ? CLIExit.failure : CLIExit.ok
        }
        do {
            try MemoryInbox.add(change, to: product, location: store.location)
        } catch {
            io.err("error: could not queue the change: \(error.localizedDescription)")
            return CLIExit.failure
        }
        exec.audit.record(AuditEvent(actor: "cli", action: "memory.\(action)", product: product.slug,
                                     detail: "removed=\(preview.removed.count) edited=\(preview.edited.count) added=\(preview.added.count)"))
        if args.switches.contains("json") {
            io.out(json(MemoryChangeReport(queued: true, removed: preview.removed.map(ProductMemory.shortID), edited: preview.edited.map(ProductMemory.shortID),
                                           added: preview.added.map(\.text), leftOut: preview.leftOut)))
        } else {
            io.out("Queued for \(product.name)'s memory: \(preview.summary).")
            if preview.leftOut > 0 { io.err("\(preview.leftOut) left out: the memory is full.") }
            io.err("\(Brand.name) applies it within a few seconds while it is open, or when it next starts.")
        }
        return CLIExit.ok
    }

    private func links(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        let sites = InstallLinks.findWordPressSites(roots: InstallLinks.defaultSearchRoots(extra: portfolio.settings.projectRoots))
        var rows: [LinkRow] = []
        for link in product.installLinks {
            guard let checkout = product.checkout(id: link.checkoutID) else { continue }
            rows.append(LinkRow(site: link.siteName, path: link.linkPath, checkout: checkout.name, state: InstallLinks.state(of: link, checkout: checkout).title, tracked: true))
        }
        for checkout in product.checkouts {
            for found in InstallLinks.existingLinks(into: checkout, sites: sites) where !rows.contains(where: { $0.path == found.linkPath }) {
                rows.append(LinkRow(site: found.siteName, path: found.linkPath, checkout: checkout.name, state: "Linked by hand", tracked: false))
            }
            for suggestion in InstallLinks.suggestions(for: checkout, existing: product.installLinks, sites: sites) where !rows.contains(where: { $0.path == suggestion.link.linkPath }) {
                rows.append(LinkRow(site: suggestion.site.name, path: suggestion.link.linkPath, checkout: checkout.name,
                                    state: suggestion.hasCopy ? "Has its own copy\(suggestion.copyVersion.map { " (\($0))" } ?? "")" : "Not linked", tracked: false))
            }
        }
        if args.switches.contains("json") {
            io.out(json(rows))
        } else if rows.isEmpty {
            io.out("No install links, and no local WordPress site to suggest.")
        } else {
            for row in rows { io.out("\(row.state.padding(toLength: 22, withPad: " ", startingAt: 0))  \(row.site) · \(row.path)") }
        }
        return CLIExit.ok
    }

    /// Links a WordPress plugin or theme checkout into a local site, or removes that link. Never overwrites.
    private func link(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        guard let siteName = args.flags["site"] else {
            io.err("usage: \(Brand.cliName) link <product> --site <local site> [--checkout <name>] [--remove]")
            return CLIExit.usage
        }
        let sites = InstallLinks.findWordPressSites(roots: InstallLinks.defaultSearchRoots(extra: portfolio.settings.projectRoots))
        guard let site = sites.first(where: { $0.name.lowercased() == siteName.lowercased() }) else {
            io.err("error: no local WordPress site \"\(siteName)\". Found: \(sites.map(\.name).joined(separator: ", "))")
            return CLIExit.failure
        }
        let checkout = args.flags["checkout"].flatMap { name in product.checkouts.first { $0.name.lowercased() == name.lowercased() } } ?? product.primaryCheckout
        guard let checkout, !product.isDemo else {
            io.err("error: \(product.name) has no local checkout.")
            return CLIExit.failure
        }
        guard let package = InstallLinks.package(at: checkout.path) else {
            io.err("error: \(checkout.name) has no WordPress plugin or theme header. Use the app's Link into Folder for other folders.")
            return CLIExit.failure
        }
        var link = InstallLink()
        link.checkoutID = checkout.id
        link.kind = package.kind
        link.destinationFolder = package.kind == .wordpressTheme ? site.themesFolder : site.pluginsFolder
        link.linkName = (checkout.path as NSString).lastPathComponent
        link.siteName = site.name
        do {
            if args.switches.contains("remove") {
                try InstallLinks.remove(link, checkout: checkout)
                io.out("Removed \(link.linkPath). \(checkout.name) was not touched.")
            } else {
                try InstallLinks.create(link, checkout: checkout)
                io.out("Linked \(link.linkPath) → \(checkout.path)")
                io.err("Track it in \(Brand.name) from the product's Install links card.")
            }
            exec.audit.record(AuditEvent(actor: "cli", action: args.switches.contains("remove") ? "link.remove" : "link.create", product: product.slug, detail: "site=\(site.name)"))
            return CLIExit.ok
        } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
    }

    private func context(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        if args.switches.contains("write") {
            do {
                let bundle = try AgentContextBundle.write(for: product, portfolio: portfolio, cache: store.loadCache(), location: contextLocation, mcp: MCPInventory.info(for: product))
                io.out(bundle.contextFile.path)
                io.err("about \(bundle.approxTokens) tokens\(bundle.relatedNames.isEmpty ? "" : ", related: \(bundle.relatedNames.joined(separator: ", "))")")
            } catch {
                io.err("error: \(error)")
                return CLIExit.failure
            }
            return CLIExit.ok
        }
        io.out(AgentPrograms.contextFile(for: product, cache: store.loadCache()))
        return CLIExit.ok
    }

    private func pack(_ args: Arguments) async -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        var targets: [(Product, LocalCheckout)] = []
        if args.switches.contains("related") {
            for link in product.contextLinks {
                if let related = portfolio.product(id: link.productID), !related.isDemo {
                    targets += related.checkouts.map { (related, $0) }
                }
            }
        } else if let name = args.flags["checkout"] {
            guard let checkout = product.checkouts.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                io.err("error: no checkout \"\(name)\".")
                return CLIExit.failure
            }
            targets = [(product, checkout)]
        } else {
            targets = product.checkouts.map { (product, $0) }
        }
        guard !product.isDemo, !targets.isEmpty else {
            io.err("error: nothing to pack. \(product.isDemo ? "\(product.name) is a demo product." : "Link a checkout first.")")
            return CLIExit.failure
        }
        let builder = PackBuilder(location: contextLocation)
        let cache = store.loadCache()
        let git = GitService()
        var failed = false
        for (owner, checkout) in targets {
            io.err("packing \(owner.name) · \(checkout.name)…")
            do {
                let snapshot = cache.git[checkout.id]?.headSHA == nil ? await git.snapshot(path: checkout.path) : cache.git[checkout.id]
                let info = try await builder.build(checkout, git: snapshot)
                io.out(info.packKept ? "\(builder.location.pack(checkout).path)  ~\(info.approxTokens) tokens, map ~\(RepoMap.defaultBudgetTokens)"
                                     : "\(builder.location.map(checkout).path)  map only: the pack was \(info.bytes / 1_000_000) MB")
            } catch {
                io.err("error: \(owner.name) · \(checkout.name): \(error)")
                failed = true
            }
        }
        return failed ? CLIExit.failure : CLIExit.ok
    }

    private func agent(_ args: Arguments) async -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. It has no folder on this Mac.")
            return CLIExit.failure
        }
        let name = args.flags["agent"] ?? portfolio.agentProgram(for: product)
        guard AgentPrograms.known.contains(name) else {
            io.err("error: unknown agent \"\(name)\". Known: \(AgentPrograms.known.joined(separator: ", "))")
            return CLIExit.usage
        }
        guard let program = ExecutableLocator.find(name, environment: [:]) else {
            io.err("error: \(name) is not installed.")
            return CLIExit.failure
        }
        let bundle: AgentContextBundle
        do {
            bundle = try AgentContextBundle.write(for: product, portfolio: portfolio, cache: store.loadCache(), location: contextLocation, mcp: MCPInventory.info(for: product))
        } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
        let command = bundle.command(program: program, model: args.flags["model"] ?? portfolio.agentModel(for: product, program: name))
        if args.switches.contains("print") {
            io.out(TerminalLauncher.copyCommand(directory: bundle.workingDirectory, command: command))
            return CLIExit.ok
        }
        exec.audit.record(AuditEvent(actor: "cli", action: "agent.start", product: product.slug,
                                     detail: "agent=\(name) related=\(bundle.relatedNames.joined(separator: ","))"))
        io.err("\(name) in \(bundle.workingDirectory)\(bundle.relatedNames.isEmpty ? "" : " with context for \(bundle.relatedNames.joined(separator: ", "))")")
        // Replace this process with the agent, so it owns the terminal.
        guard FileManager.default.changeCurrentDirectoryPath(bundle.workingDirectory) else {
            io.err("error: cannot enter \(bundle.workingDirectory)")
            return CLIExit.failure
        }
        let argv = command.map { strdup($0) } + [nil]
        execv(program.path, argv)
        io.err("error: could not start \(name): \(String(cString: strerror(errno)))")
        return CLIExit.failure
    }
}

/// Starts the granted program and waits for it.
public enum ChildProcess {
    /// With `redactOutput` the program's output passes through the redactor, which removes
    /// the exact values that were granted. Without it the program owns the terminal.
    public static func run(_ plan: ExecPlan, redactOutput: Bool) async -> Int32 {
        let process = Process()
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.environment = plan.environment
        process.currentDirectoryURL = plan.workingDirectory
        process.standardInput = FileHandle.standardInput
        let redactor = Redactor(knownValues: plan.secretValues)
        var streams: [(pipe: Pipe, target: FileHandle, buffer: LineBuffer)] = []
        if redactOutput {
            for (target, isError) in [(FileHandle.standardOutput, false), (FileHandle.standardError, true)] {
                let pipe = Pipe()
                let buffer = LineBuffer()
                streams.append((pipe, target, buffer))
                if isError { process.standardError = pipe } else { process.standardOutput = pipe }
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    // readChunk removes the handler at end of file, and never throws on a failed read.
                    let data = SystemProcessRunner.readChunk(handle)
                    guard !data.isEmpty else { return }
                    for line in buffer.feed(data) { target.write(Data((redactor.redact(line) + "\n").utf8)) }
                }
            }
        }
        // Ctrl-C reaches the child through the terminal's process group. The parent waits for it.
        signal(SIGINT, SIG_IGN)
        defer { signal(SIGINT, SIG_DFL) }
        let status: Int32? = await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                FileHandle.standardError.write(Data("error: could not start \(plan.executable.lastPathComponent): \(error.localizedDescription)\n".utf8))
                continuation.resume(returning: nil)
            }
        }
        for stream in streams {
            let handle = stream.pipe.fileHandleForReading
            handle.readabilityHandler = nil
            // What is still in the pipe, read without blocking, then the last unfinished line.
            for line in stream.buffer.feed(SystemProcessRunner.drain(handle)) { stream.target.write(Data((redactor.redact(line) + "\n").utf8)) }
            let rest = stream.buffer.flush()
            if !rest.isEmpty { stream.target.write(Data(redactor.redact(rest).utf8)) }
        }
        return status ?? CLIExit.failure
    }
}

/// Splits a byte stream into lines, so a secret split across two reads is still matched.
final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func feed(_ data: Data) -> [String] {
        lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let newline = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...newline)
            }
            return lines
        }
    }

    /// The text after the last newline.
    func flush() -> String {
        lock.withLock {
            defer { pending = Data() }
            return String(decoding: pending, as: UTF8.self)
        }
    }
}

private extension String {
    func leftPad(_ width: Int) -> String { count >= width ? self : String(repeating: " ", count: width - count) + self }
}
