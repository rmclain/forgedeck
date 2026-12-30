import Foundation

// The `forgedeck` agent skill. An agent loads only its description at the start of a session; the body is read
// when a task needs it. The body sends the agent to the CLI, so it is never out of date: `list` finds the product,
// `context --write` prints the context file, and the task decides what else to read.

public enum ForgeDeckSkill {
    public static let name = "forgedeck"
    /// Marks a copy ForgeDeck wrote, so it never replaces or removes a skill of the same name it did not write.
    public static let marker = "<!-- Written by \(Brand.name). It rewrites this file; edits are lost. -->"

    public static let description = "Find a ForgeDeck product and the context a task needs: its folder, CONTEXT.md, related products, "
        + "what is deployed, CI failures, links, and variable names. Use when the person names a product or project, asks to work on one, "
        + "asks what is deployed or broken, asks how to run or set up a product, asks whether leads or sales come in, asks to plan a feature or plan work out (in ForgeDeck), or needs a secret or environment variable."

    /// The SKILL.md text. `cli` is the command to run: the installed link or the app's own binary.
    public static func text(cli: String) -> String {
        let tool = cli.contains(" ") ? "\"\(cli)\"" : cli
        return """
        ---
        name: \(name)
        description: \(description)
        \(allowedToolsLine(cli: cli))
        ---
        \(marker)

        # ForgeDeck

        ForgeDeck tracks the products on this Mac. `\(tool)` is its command line. Every command below only reads, except `product add`, \
        which adds a folder, `secret put`, which stores a value, and `secret run` and `exec`, which run one program with secrets. Read only what the task needs, when it needs it.

        ## 1. Find the product

        Run `\(tool) find <the person's words>` (a number from `\(tool) find` works too). Exit 0 names one product and its folder. \
        Exit 2 lists the products that fit: ask which one. Exit 1: nothing fits; show `\(tool) find` and ask. Never guess between two.
        When the person asks to add a project folder to ForgeDeck, run `\(tool) product add <folder> [--name <name>] [--group <group>]`. It prints the product's slug.
        If the session is already on a product (the person used /product), the person means that one unless they name another.

        ## 2. Read what the task needs

        | The task | Read |
        |---|---|
        | Change code, fix a bug, review, explain | `\(tool) context <slug> --write` prints the context file's path. Read that file, then `cd` into the folder it names. |
        | What is deployed, is it up, what changed | `\(tool) status <slug> --json` |
        | CI is failing | `\(tool) ci <slug> --brief` |
        | Dashboards, admin, docs links | `\(tool) links <slug>` |
        | Needs a secret or environment variable | `\(tool) secret list <slug>` for the names. Run the program with `\(tool) secret run <slug> [--env <environment>] -- <program> …`: it gets the values in its environment and they are masked in its output. Store a value you have with `<command> \\| \(tool) secret put <slug> NAME`. Never print a value or put one on a command line. |
        | Touches another product | The context file's related products. Read their real files; change them only when asked. |

        Do not read the context file for a question that `status`, `ci`, or `links` answers.

        ## Plan a feature in ForgeDeck

        When the person says "plan this", "plan that feature out", "make a plan for …", or asks for a plan in \(Brand.name), \
        the plan goes into \(Brand.name)'s Plans, where they review it and approve each task. Plan only: change no code.

        1. Find the product (step 1), unless the session is already on it. Read the code the work touches. \(FeaturePlans.planningReadRule)
        2. If something important is unclear, ask up to four short numbered questions in one message and wait. Skip what the code answers.
        3. Write the plan as JSON to a file outside the project (a temporary file), in this form:
           `\(PlanInbox.format.replacingOccurrences(of: "\n", with: " "))`
           Steps go in the order you would do them, usually 3 to 12, ids "1", "2", and so on. Each step is one agent session: one area \
        of the code and a handful of files, finished and tested on its own, with acceptance criteria and dependencies in its detail. \
        Files are relative to the product's folder. Mark a step optional when the feature works without it. \(FeaturePlans.planningStepRule) \(FeaturePlans.planningSelfReview) Each step runs later with \
        no one watching, so give it 0 to \(FeaturePlans.maxStepQuestions) questions it will have to decide, each with your prediction.
        4. Run `\(tool) plan check <slug> <file>` and fix every problem it prints.
        5. Run `\(tool) plan add <slug> <file> --brief "<what the person asked for, in their words>"`.
        6. Tell the person the plan is in \(Brand.name) under the product's Plans, ready to review, and stop. They can audit it there, \
        untick steps, add notes, and approve; \(Brand.name) then runs one task at a time.

        ## Set up production or another environment

        You cannot add an environment yourself; you propose one and the person approves it in \(Brand.name).

        1. Find where the product runs from its own files: deploy workflows (`.github/workflows`, look for `environment:`), \
        `vercel.json`, `netlify.toml`, `fly.toml`, `CNAME`, Docker or server configs, a WordPress plugin's `Plugin URI`, the README. \
        Ask the person for anything you cannot find. Never guess a domain.
        2. Look for a URL that names the running release (a `forgedeck-release.json`, `/version`, `/health` with a commit, \
        or for a WordPress plugin its served `readme.txt` with a `Stable tag`) \
        and a health URL. Check them with a plain GET. If none exists and the person wants one, add a small file or route that \
        returns `{"commit_sha": "…", "version": "…"}` from the deploy, in a separate change they approve.
        3. Write `.forgedeck/environments.json` in the product's folder:
           `{"environments": [{"tier": "production", "name": "Production", "domains": ["example.com"], \
        "versionURL": "https://example.com/forgedeck-release.json", "healthURL": "https://example.com/health", \
        "github": "production", "note": "which files told you"}]}`
           Tiers: production, staging, development, preview, custom. Domains are hosts only. URLs are https.
        4. Run `\(tool) env check <slug>` and fix every problem it prints.
        5. Tell the person, in one line, to press Review… in the Ready to review banner at the top of the \(Brand.name) window (or Review… on Proposed environments, on the product's Overview). Nothing is added before that.

        ## Set up how a product runs

        When the person asks how to run, start, launch, or test a product, or to set up its Play button:

        1. Find the one command that launches it from its own files (README run section, package scripts, a run or build script, \
        compose file). Start it once to check it launches, then stop it. Keep it quick: no tests, no full rebuilds, no code fixes.
        2. Write `.forgedeck/run.json` in its folder, best first:
           `{"commands": [{"label": "Start Dev Server", "kind": "web", "steps": [["npm", "install"], ["npm", "run", "dev"]], \
        "url": "http://localhost:5173", "note": "package.json dev script"}, {"label": "Run Tests", "steps": [["npm", "test"]]}]}`
           kind web, desktop, mobile, or site goes on Play; leave it out for tests and builds. Each step is a program and its \
        arguments: no shell strings, `&&`, or pipes. url is a page on this Mac. Nothing that deploys, publishes, or pushes.
        3. Run `\(tool) run check <slug>` and fix every problem it prints.
        4. Tell the person, in one line, to press Review… in the Ready to review banner at the top of the \(Brand.name) window (or press Play on the product): it shows the command and runs it on Save. Nothing is saved before that.

        ## Leads, signups, and purchases

        When the person asks whether leads, sales, or signups reach \(Brand.name), or to set that up:

        1. Run `\(tool) leads <slug>`. It shows each metrics source, when it last answered, counts, and the newest lead.
        2. If there is no source, or it misses something: look first, change nothing. Find what the product collects (forms, signups, \
        orders, subscriptions, bookings) and where each is stored. Tell the person in a short table and ask which ones \(Brand.name) \
        should see, and whether to set up the check now. Wait for the answer.
        3. To set it up, the person chooses Set Up Leads… on the product in \(Brand.name): it makes the token in the Keychain and \
        starts an agent with the token's hash and the companion contract. Never ask for the token itself.
        4. The metrics source is proposed in `.forgedeck/environments.json` with "metricsURL" and "metricsToken" (a variable name), \
        checked with `\(tool) env check <slug>`, and added when the person presses Review….

        ## Suggest skills for a product

        When the person asks which skills, plugins, or add-ons would help with a product:

        1. Run `\(tool) skills <slug>` to see what is already chosen. Look at the product and its recent work, then find skills \
        that fit (GitHub skills repositories, skills.sh, `claude plugin list --available --json`). Read each one before suggesting it.
        2. Write `.forgedeck/skills.json`: `{"skills": [{"name": "skill-folder", "repo": "owner/repo", "why": "…"}, \
        {"name": "plugin", "plugin": "plugin", "marketplace": "owner/repo", "includes": ["skills", "hooks"]}]}`. Install nothing.
        3. Run `\(tool) skills check <slug>`, then tell the person to press Install in \(Brand.name) › the product › Development › Skills.

        ## The paired Mac (Remote Mac)

        When the person's plans run on another Mac paired in Settings › Remote Mac, drive it from here; the host decides what this Mac may do:
        - `\(tool) remote status`, `\(tool) remote list`, `\(tool) remote open <slug>`: its products, each plan's tasks, and the running agent's last lines.
        - `\(tool) remote terminals <slug>`: its terminals there, with each agent's id and last lines.
        - `\(tool) remote plan new <slug> "<goal>" [--start | --unattended]`: an agent there writes the plan; `--unattended` approves it as written \
        and runs every task. Use `--unattended` only when the person asks for it. `\(tool) remote plan add <slug> <file | ->`: add a plan you wrote.
        - `\(tool) remote plan approve|start|pause|resume|restart <slug> [<plan-id>] [--auto-continue]`.
        - `\(tool) remote prompt <slug> "<prompt>"` starts an agent there; `\(tool) remote send <slug> "<text>" [--terminal <id>]` types into its running agent; \
        `\(tool) remote reply <slug> <answer>` answers its question. Never put a secret value in a prompt.
        - `\(tool) remote secrets push [<slug>…]` sends this Mac's secrets to the host's Keychain. It asks the person for Touch ID; run it only when they ask.
        - `\(tool) remote transfer <slug>` copies a product's code folders and record to the paired Mac (this Mac's copy stays). Run it only when the person asks.

        ## The agents across every product (ForgeMaster)

        When the person asks what their agents are doing, what is stuck, or how much usage is left, run `\(tool) agents` or `\(tool) terminal list`: \
        each plan task an agent is on, its state in words (working, waiting on you, out of usage, blocked), the usage left per \
        agent, and the overnight queue. Use `\(tool) terminal tail <session-id|slug> --lines 60` to read what a stuck or waiting terminal actually printed, \
        and `\(tool) plan show <slug> [<plan-id>]` to inspect steps, gates, checkpoints, and critique findings. Answer in a few lines. To act:
        - `\(tool) plan start <slug> [<plan-id>] [--auto-continue] --from remote`: approve a ready plan, or start the next task \
        on an executing one. It answers at once with what started (or why not). Only when it says \(Brand.name) is not answering, \
        queue it instead: `\(tool) request approve <slug> [<plan-id>] --from remote` or `\(tool) request start-task <slug> [<plan-id>] --from remote`.
        - `\(tool) terminal watch <session-id|slug> --from remote`: follow a terminal until its agent waits on the person or ends \
        (up to 9 minutes; run it again to keep watching). Use it after starting work instead of reading `terminal tail` over and over.
        - `\(tool) request pause|resume|restart <slug> --from remote`: pause, resume, or restart the running task.
        - `\(tool) request switch <slug> <agent> --from remote`: continue the product's running task with another agent.
        - `\(tool) request queue|unqueue <slug> --from remote`, `\(tool) request start-queue [HH:MM] --from remote`, `\(tool) request stop-queue --from remote`: manage the overnight queue.
        - `\(tool) reply <id|slug> <answer> --from remote`: answer an agent waiting in a terminal (see below).
        - `\(tool) actions run <slug> "<label>"`: run an approved, non-production local action (tests, build, Play).
        - `\(tool) issue done|reopen|plan <slug> <id>...`: close, reopen, or start a plan from local issues.
        - `\(tool) alerts` / `\(tool) alerts ack|snooze <id>` / `\(tool) refresh [<slug>]`: inspect or triage incidents and refresh status.
        - `\(tool) request groups <slug>=<Group>... --from remote`: suggest sidebar groups; the person accepts them in the app.
        Only make a request the person asked for. Say what you did.

        ## When the person is away (answering agents from a phone)

        The person may be on their phone in a remote session, asking what their agents want. Keep it short.
        1. `\(tool) attention` lists what waits on them. A `question` row is an agent asking something in a terminal: its question, \
        its numbered choices, and the reply command. `your_turn` is an agent that finished and waits for its next message. \
        `plan_ready` is a plan to approve.
        2. Before answering, read what the agent asks with `\(tool) terminal tail <id> --lines 40`, and tell the person in a line or two: \
        what it wants to do and the choices. Never pick for them.
        3. Answer with what the person said: `\(tool) reply <id> <number | the choice's words | text> --from remote`. \
        A menu choice is pressed as its number. To type instead of choosing (choice "No, and tell it what to do"), \
        reply with the number first, then reply again with the text. `--esc` presses Esc.
        4. A plan's questions: `\(tool) plan show <slug> <plan-id>` numbers them Q<step>.<n> with the agent's prediction. \
        Approve with the person's answers: `\(tool) request approve <slug> <plan-id> --answer "2.1=<answer>" --from remote`.
        5. When the person says "tell me when an agent needs me", run `\(tool) attention --wait` (it waits up to 9 minutes and \
        prints only what is new). Report what came in; if nothing did and they asked you to keep watching, run it again.
        Never approve a production action or a remote write for the person: say it waits for them at the Mac.

        ## Rules

        - One product per task. Never change two products unless the person asks for exactly that.
        - The context file starts with the product's Memory (`\(tool) memory <slug>` prints it too): rules and key facts from the person \
        and earlier sessions, each with an id in brackets. Follow the rules. When you learn something lasting the next session would need, \
        run `\(tool) memory add <slug> "<one sentence>" --kind rule|note`, or write `\(ProductMemory.relativePath)` in the product's folder. \
        Keep the list lean: `\(tool) memory edit <slug> <id> "<text>"`, `\(tool) memory remove <slug> <id>...`, and \
        `\(tool) memory merge <slug> <id> <id>... --into "<one sentence>"` fix, drop, or combine items. Change the person's rules only when they ask \
        or one is plainly a repeat. Removed items can be restored in \(Brand.name).
        - To note a follow-up for the person (a bug you saw, work left for later), add it to the product's Issues list with \
        `\(tool) issue add <slug> "<one-line title>" --notes "<details>"`. `\(tool) issue list <slug>` shows what is already there.
        - `secret run` and `exec` run no shell: `$NAME` in an argument stays literal. The program reads the value from its environment, \
        or put the command in a script and run that: `\(tool) secret run <slug> -- ./script.sh`.
        - Production secrets need Touch ID at the Mac. If the person is not at the Mac, say so and stop.
        - Never deploy, push to a shared branch, publish, or change remote or production data unless the person asks.

        """
    }

    // MARK: Permissions

    /// The CLI calls the skill and the commands make that only read, or write a context file into ForgeDeck's own
    /// context folder. Claude Code runs them without asking. `exec`, `open`, `agent`, `link`, `ci --fix`, and
    /// `doctor` (which may reach SSH hosts) are left out, so those still ask.
    public static func allowedCommands(cli: String) -> [String] {
        let tool = cli.contains(" ") ? "\"\(cli)\"" : cli
        let bare = ["find", "list", "usage", "agents", "alerts", "attention", "git status", "mcp", "audit", "terminal list", "plan list --all"].map { "\(tool) \($0)" }
        let withArguments = ["find", "list", "context", "memory", "status", "links", "leads", "skills", "issue list", "plan list", "plan show", "plan check", "secret list", "env check", "run check", "blueprint check",
                             "agents", "usage", "alerts", "attention", "git status", "mcp", "releases", "audit", "actions list", "terminal list", "terminal tail", "terminal watch"]
            .map { "\(tool) \($0) *" }
        return (bare + withArguments + ["\(tool) ci * --brief"]).sorted()
    }

    /// The same commands as Claude Code `Bash(…)` permission rules.
    public static func allowRules(cli: String) -> [String] { allowedCommands(cli: cli).map { "Bash(\($0))" } }

    /// `allowed-tools` frontmatter for a skill or command file.
    static func allowedToolsLine(cli: String) -> String {
        "allowed-tools: " + allowRules(cli: cli).map { "\"\($0.replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
    }

    // MARK: Slash commands

    /// `/products` and `/product`: typed by the person, never started by the agent on its own.
    public static let commandNames = ["products", "product"]

    public static func listCommand(cli: String) -> String {
        let tool = cli.contains(" ") ? "\"\(cli)\"" : cli
        return """
        ---
        name: products
        description: List the \(Brand.name) products on this Mac, numbered, so the person can pick one with /product.
        disable-model-invocation: true
        argument-hint: "[part of a name]"
        \(allowedToolsLine(cli: cli))
        ---
        \(marker)

        Run `\(tool) find` and show its output as it is: numbered products by group, each with its folder. \
        If the person typed words after /products ($ARGUMENTS), run `\(tool) find <those words>` instead.
        Then say, in one line: reply `/product <number or name>` to work on one. Read nothing else.
        """
    }

    public static func pickCommand(cli: String) -> String {
        let tool = cli.contains(" ") ? "\"\(cli)\"" : cli
        return """
        ---
        name: product
        description: Work on one \(Brand.name) product, found by its number from /products or part of its name. Loads its context and keeps the session on it.
        disable-model-invocation: true
        argument-hint: "<number or part of a name>"
        \(allowedToolsLine(cli: cli))
        ---
        \(marker)

        The person typed: $ARGUMENTS

        1. Nothing typed: run `\(tool) find`, show the list, and ask which one. Stop there.
        2. Run `\(tool) find <what they typed>`, with each word as its own argument.
           - Exit 0: it names one product, its slug, and its folders.
           - Exit 2: several fit. Show them with their numbers and ask which. Stop there.
           - Exit 1: none fit. Show `\(tool) find` and ask. Stop there.
        3. Run `\(tool) context <slug> --write` and read the file it prints, its Memory section first. Then `cd` into the product's first folder.
        4. Reply in at most three short lines: "On <name>", its folder, and the branch or anything urgent the context shows. \
        Ask what to do. Change nothing yet.
        5. For the rest of this session, "it", "the app", and "the project" mean this product, and work happens in its folders only. \
        If the person names a different product, ask before switching, then do these steps again for it.
        """
    }

    /// Every file ForgeDeck installs: the skill and the two commands, by folder name.
    public static func files(cli: String) -> [(name: String, text: String)] {
        [(name, text(cli: cli)), ("products", listCommand(cli: cli)), ("product", pickCommand(cli: cli))]
    }

    /// Writes `<skills>/forgedeck/SKILL.md` and the commands' folders. Refuses to replace a `forgedeck` folder that
    /// ForgeDeck did not write; a command folder of someone else's is left alone and that command is not installed.
    @discardableResult
    public static func install(in skills: URL, cli: String) throws -> Bool {
        var changed = false
        for (folderName, text) in files(cli: cli) {
            let folder = skills.appending(path: folderName, directoryHint: .isDirectory)
            let file = folder.appending(path: "SKILL.md")
            if FileManager.default.fileExists(atPath: folder.path), !isOurs(file) {
                guard folderName == name else { continue }
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.path,
                    NSLocalizedDescriptionKey: "\(folder.path) holds a skill \(Brand.name) did not write. Rename or remove it first."])
            }
            let data = Data(text.utf8)
            if (try? Data(contentsOf: file)) == data { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            changed = true
        }
        return changed
    }

    /// Removes the skill and the commands, each only when ForgeDeck wrote it.
    public static func remove(from skills: URL) throws {
        for folderName in [name] + commandNames {
            let folder = skills.appending(path: folderName, directoryHint: .isDirectory)
            guard isOurs(folder.appending(path: "SKILL.md")) else { continue }
            try FileManager.default.removeItem(at: folder)
        }
    }

    public static func isInstalled(in skills: URL) -> Bool { isOurs(skills.appending(path: "\(name)/SKILL.md")) }

    static func isOurs(_ file: URL) -> Bool {
        (try? String(contentsOf: file, encoding: .utf8))?.contains(marker) == true
    }

    /// Claude Code's own skills folder, read by every Claude Code session on this Mac.
    public static var claudeSkills: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/skills", directoryHint: .isDirectory)
    }
}
