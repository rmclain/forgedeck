import Foundation

// Built-in stdio MCP server (`forgedeck mcp-server`).
// Implements JSON-RPC 2.0 over newline-delimited stdin/stdout per the Model Context Protocol spec.
// Read-only tools read portfolio.json / cache.json / overseer.json directly (or query ForgeDeck.app via
// RemoteIPC for live terminal state). State-changing tools go through RemoteIPC (with inbox fallback for
// memory/issues/plans when the app is closed) so ForgeDeck.app remains the sole writer of portfolio.json.
// No secret value is ever returned by any tool or resource.

public struct ForgeDeckMCPServer: Sendable {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "forgedeck"

    public var store: PortfolioStore

    public init(store: PortfolioStore = PortfolioStore()) {
        self.store = store
    }

    // MARK: Main stdio loop

    public func runStdio() async -> Int32 {
        let stdin = FileHandle.standardInput
        let stdout = FileHandle.standardOutput
        var buffer = Data()
        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                let trimmed = lineData.filter { $0 != 0x0D }
                guard !trimmed.isEmpty else { continue }
                if let reply = await handleLine(Data(trimmed)) {
                    var out = reply
                    out.append(0x0A)
                    stdout.write(out)
                }
            }
        }
        return CLIExit.ok
    }

    /// Processes a single JSON-RPC request line. Returns nil for notifications (no id).
    public func handleLine(_ data: Data) async -> Data? {
        guard let req = try? JSONCoding.decoder().decode(JSONValue.self, from: data),
              case .object(let obj) = req else {
            return encodeResponse(id: .null, error: (-32700, "Parse error: invalid JSON"))
        }
        let id = obj["id"]
        guard let method = obj["method"]?.stringValue else {
            return id.map { encodeResponse(id: $0, error: (-32600, "Invalid Request: missing method")) }
        }
        // Notifications have no id and must not receive a response.
        if id == nil || method.hasPrefix("notifications/") { return nil }
        let params = obj["params"]?.objectValue ?? [:]
        let result = await dispatch(method: method, params: params)
        switch result {
        case .success(let value):
            return encodeResponse(id: id ?? .null, result: value)
        case .failure(let err):
            return encodeResponse(id: id ?? .null, error: (err.code, err.message))
        }
    }

    private struct RPCError: Error {
        var code: Int
        var message: String
    }

    private func encodeResponse(id: JSONValue, result: JSONValue? = nil, error: (Int, String)? = nil) -> Data {
        var envelope: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": id,
        ]
        if let error {
            envelope["error"] = .object(["code": .int(error.0), "message": .string(error.1)])
        } else {
            envelope["result"] = result ?? .object([:])
        }
        return (try? JSONCoding.encoder(pretty: false).encode(JSONValue.object(envelope))) ?? Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"encode failed\"}}".utf8)
    }

    // MARK: Protocol Dispatch

    private func dispatch(method: String, params: [String: JSONValue]) async -> Result<JSONValue, RPCError> {
        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"]?.stringValue ?? Self.protocolVersion
            return .success(.object([
                "protocolVersion": .string(clientVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string(Self.serverName),
                    "version": .string(CLI.version),
                ]),
                "instructions": .string("ForgeDeck manages software products on this Mac. Use find_product or list_products first, read only what the task needs, and never deploy or mutate production unless explicitly asked."),
            ]))

        case "ping":
            return .success(.object([:]))

        case "tools/list":
            return .success(.object(["tools": .array(Self.toolDefinitions)]))

        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return .failure(RPCError(code: -32602, message: "Missing tool name"))
            }
            let args = params["arguments"]?.objectValue ?? [:]
            return .success(await callTool(name: name, args: args))

        case "resources/list":
            return .success(.object(["resources": .array(listResources())]))

        case "resources/read":
            guard let uri = params["uri"]?.stringValue else {
                return .failure(RPCError(code: -32602, message: "Missing resource uri"))
            }
            return readResource(uri: uri)

        default:
            return .failure(RPCError(code: -32601, message: "Method not found: \(method)"))
        }
    }

    // MARK: Tool Definitions

    private static func schema(properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var obj: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty { obj["required"] = .array(required.map(JSONValue.string)) }
        return .object(obj)
    }

    private static func prop(_ type: String, _ desc: String, enumValues: [String]? = nil) -> JSONValue {
        var obj: [String: JSONValue] = ["type": .string(type), "description": .string(desc)]
        if let enumValues { obj["enum"] = .array(enumValues.map(JSONValue.string)) }
        return .object(obj)
    }

    private static func tool(name: String, description: String, inputSchema: JSONValue,
                             readOnly: Bool, destructive: Bool = false, idempotent: Bool = false) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(idempotent),
                "openWorldHint": .bool(false),
            ]),
        ])
    }

    public static let toolDefinitions: [JSONValue] = [
        // Read-only tools
        tool(name: "list_products",
             description: "List all products in ForgeDeck with slug, name, group, lifecycle, status, and environments.",
             inputSchema: schema(properties: [:]), readOnly: true, idempotent: true),
        tool(name: "find_product",
             description: "Resolve a product by number or natural-language words. Returns exact match or disambiguation candidates.",
             inputSchema: schema(properties: ["query": prop("string", "Product name, slug, number, or partial words. Empty lists all workable products.")]),
             readOnly: true, idempotent: true),
        tool(name: "get_work_status",
             description: "Portfolio-wide status of active plans, running agent sessions, overnight queue, and AI tool usage left.",
             inputSchema: schema(properties: [:]), readOnly: true, idempotent: true),
        tool(name: "get_product_status",
             description: "Detailed status for one product: local checkouts, Git/GitHub/staging/production drift chain, open incidents, and leads summary.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug")], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "get_product_context",
             description: "Generate and return CONTEXT.md for a product (memory rules, stack, Git state, related products, variable names—never secret values).",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "write": prop("boolean", "Write CONTEXT.md to ForgeDeck's context folder and return its path + content (default true)."),
             ], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "list_plans",
             description: "List plans for one product or across all active products (omit product to list all), optionally filtered by phase.",
             inputSchema: schema(properties: [
                "product": prop("string", "Optional product slug. Omit to list plans across every active product."),
                "phase": prop("string", "Optional phase filter", enumValues: ["planning", "ready", "executing", "done"]),
             ]),
             readOnly: true, idempotent: true),
        tool(name: "get_attention",
             description: "Portfolio-wide rollup of everything waiting on the person: agents asking a question in a terminal (with the question, its numbered choices, and the reply command), blocked or stopped plan tasks, failed checks, unreadable checkpoints, ready plans, and open alerts. With wait_seconds, waits until something new needs the person and returns only once it does or the time runs out.",
             inputSchema: schema(properties: [
                "wait_seconds": prop("integer", "Optional. Wait up to this many seconds (max 300) for something new; returns {timedOut, new, items}."),
             ]), readOnly: true, idempotent: true),
        tool(name: "get_plan",
             description: "Inspect one plan in detail: steps, completion/skip state, verification & review gates, checkpoints, critique findings, and overseer notes.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "plan": prop("string", "Plan ID prefix or exact name. Omit for the latest active/ready plan."),
             ], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "list_issues",
             description: "List local issues (open, queued, optionally done) and unimported GitHub issues for a product.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "include_done": prop("boolean", "Include completed issues (default false)."),
             ], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "list_memory",
             description: "Read a product's Memory (rules and notes agents follow first) with 8-character short IDs.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug")], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "list_secrets",
             description: "List a product's secrets by name, with their fields and environments. Never returns a value. To use them, run "
                 + "`forgedeck secret run <product> [--env <environment>] -- <program>` in a shell: the program gets the values in its environment "
                 + "and they are masked in its output. To store a value you have, pipe it: `<command> | forgedeck secret put <product> NAME`.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug"),
                                              "env": prop("string", "Only secrets delivered in this environment: development, staging, production, preview")],
                                 required: ["product"]),
             readOnly: true, idempotent: true),
        // The paired Mac (Settings › Remote Mac): the host checks the pairing and what this Mac may do.
        tool(name: "remote_status",
             description: "The paired remote Mac (the host that runs plans): its name, what it lets this Mac do, and its products with status, open plans, and issues.",
             inputSchema: schema(properties: [:]), readOnly: true, idempotent: true),
        tool(name: "remote_open_product",
             description: "Open one product on the paired remote Mac: status, what waits on the person, every plan with each task's status, the running agent's last lines (secrets masked), its terminals, open issues, and actions it may run.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug or name on the remote Mac")], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "remote_terminals",
             description: "A product's terminals on the paired remote Mac, newest first: each agent's id, state, whether it waits on the person, and its last lines (secrets masked); shells by title only. "
                 + "Pass a terminal's id to remote_prompt with to=running to type into that agent.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug or name on the remote Mac")], required: ["product"]),
             readOnly: true, idempotent: true),
        tool(name: "remote_create_plan",
             description: "Create a plan for a product on the paired remote Mac. With goal: an agent there reads the code and writes the plan (needs Run plans access). "
                 + "With plan_json: a plan you wrote, in the same JSON as submit_plan, added ready to review (needs Add work). Nothing is built until it is approved.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug on the remote Mac"),
                "goal": prop("string", "What to build, in plain words. The remote agent plans it."),
                "plan_json": prop("string", "A finished plan as JSON. Use this or goal."),
                "brief": prop("string", "With plan_json: the request the plan answers."),
                "agent": prop("string", "Optional agent: claude, codex, gemini, agy, grok, …"),
                "start_when_ready": prop("boolean", "With goal: approve the plan as written and start its first task as soon as the agent finishes it."),
                "unattended": prop("boolean", "With goal: start it when ready and run every task after it without waiting (auto-continue)."),
             ], required: ["product"]), readOnly: false),
        tool(name: "remote_control_plan",
             description: "Approve, start, pause, resume, or restart a plan on the paired remote Mac (needs Run plans access).",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug on the remote Mac"),
                "action": prop("string", "What to do", enumValues: ["approve", "start", "pause", "resume", "restart"]),
                "plan": prop("string", "Plan ID prefix or name. Omit for the product's current plan."),
                "auto_continue": prop("boolean", "Keep going task after task without waiting (approve/start)."),
                "agent": prop("string", "Optional agent for the next task."),
             ], required: ["product", "action"]), readOnly: false),
        tool(name: "remote_prompt",
             description: "Proxy a prompt to a product on the paired remote Mac (needs Run plans access). to=new starts an agent there with the prompt; "
                 + "to=running types it into the product's running agent (or the one named by terminal, from remote_terminals); to=reply answers the agent waiting on a question. Never send a secret value.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug on the remote Mac"),
                "prompt": prop("string", "The prompt, or the answer for to=reply"),
                "to": prop("string", "Where it goes (default new)", enumValues: ["new", "running", "reply"]),
                "agent": prop("string", "Optional agent for to=new"),
                "model": prop("string", "Optional model for to=new"),
                "terminal": prop("string", "For to=running: the agent terminal's id or its first 8 characters"),
             ], required: ["product", "prompt"]), readOnly: false),
        tool(name: "remote_add_issue",
             description: "Add an issue to a product on the paired remote Mac (needs Add work access).",
             inputSchema: schema(properties: ["product": prop("string", "Product slug on the remote Mac"), "text": prop("string", "The issue: a title line, then details")],
                                 required: ["product", "text"]), readOnly: false),
        tool(name: "remote_sync_secrets",
             description: "Send this Mac's Keychain secrets to the paired remote Mac's Keychain, for the same products there, so its plans can use them. "
                 + "Values never pass through you. Asks for Touch ID at this Mac, and the remote Mac must accept secrets from this one.",
             inputSchema: schema(properties: [
                "products": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                     "description": .string("Product slugs; their secrets and the shared ones they use. Omit for every product.")]),
                "keep_existing": prop("boolean", "Leave values already set there (default false: replace them)."),
             ]), readOnly: false),
        tool(name: "remote_transfer_product",
             description: "Copy a product from this Mac to the paired remote Mac so work on it can continue there: its code folders (with git history and uncommitted work; "
                 + "node_modules, build folders and .env files left out) and its ForgeDeck record (plans, issues, actions). This Mac's copy is unchanged. "
                 + "Needs Run plans access there. Run it only when the person asks to move or transfer a project.",
             inputSchema: schema(properties: ["product": prop("string", "Product slug on this Mac")], required: ["product"]), readOnly: false),
        tool(name: "list_terminals",
             description: "List live in-app terminals running in ForgeDeck (plan tasks, agent sessions, recipes, shells).",
             inputSchema: schema(properties: ["product": prop("string", "Optional product slug filter")]),
             readOnly: true, idempotent: true),
        tool(name: "read_terminal",
             description: "Read the last N ANSI-stripped lines of a ForgeDeck terminal to see errors, prompts, or questions, with when it last printed. When the app cannot answer, or the terminal has ended, this reads the log the app saved (marked live: false).",
             inputSchema: schema(properties: [
                "target": prop("string", "Terminal session ID prefix or product slug"),
                "lines": prop("integer", "Number of lines to return (default 60, max 400)"),
             ], required: ["target"]),
             readOnly: true, idempotent: true),
        tool(name: "agent_access",
             description: "Read or set what each coding agent may do without asking when ForgeDeck starts it for hands-off work (plan tasks, helpers, reviews): ask (agent default), edits (accept file edits), auto (edits and commands in the project, sandboxed where the agent can), full (no prompts, no sandbox). Applied as that session's flags; no agent config file changes. Omit agent to read.",
             inputSchema: schema(properties: [
                "agent": prop("string", "Agent program: claude, codex, agy, gemini, grok"),
                "access": prop("string", "Access level", enumValues: AgentAccess.allCases.map(\.rawValue)),
             ]),
             readOnly: false),
        tool(name: "watch_terminal",
             description: "Follow a ForgeDeck terminal: returns the new output once the agent waits on the person (with its question and choices), ends, or wait_seconds pass. Use it instead of polling read_terminal.",
             inputSchema: schema(properties: [
                "target": prop("string", "Terminal session ID prefix or product slug"),
                "wait_seconds": prop("integer", "How long to follow, 5 to 300 (default 120)"),
             ], required: ["target"]),
             readOnly: true, idempotent: true),
        tool(name: "reply_to_agent",
             description: "Answer an agent waiting in a ForgeDeck terminal. On a numbered menu (permission prompt, multiple choice) give the choice number or its words; it is pressed as a key. Otherwise the text is typed and sent with Return. Set escape to leave a menu first and type instead.",
             inputSchema: schema(properties: [
                "target": prop("string", "Terminal session ID prefix (from get_attention) or product slug"),
                "answer": prop("string", "Choice number, choice words, or the text to send"),
                "escape": prop("boolean", "Press Esc before answering (leave a menu to type instead). Alone, just presses Esc."),
             ], required: ["target"]),
             readOnly: false),
        tool(name: "list_alerts",
             description: "List open (or all) incidents/alerts across the portfolio or for one product.",
             inputSchema: schema(properties: [
                "product": prop("string", "Optional product slug filter"),
                "include_resolved": prop("boolean", "Include acknowledged/resolved incidents (default false)"),
             ]),
             readOnly: true, idempotent: true),
        tool(name: "get_usage",
             description: "AI coding tool usage and remaining quota windows on this Mac (Claude Code, Codex, OpenCode, agy, Grok).",
             inputSchema: schema(properties: [:]), readOnly: true, idempotent: true),

        // State-changing tools
        tool(name: "manage_memory",
             description: "Add, edit, remove, or merge items in a product's Memory.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "action": prop("string", "Operation to perform", enumValues: ["add", "edit", "remove", "merge"]),
                "text": prop("string", "Text for add/edit, or merged text for merge"),
                "kind": prop("string", "Item kind", enumValues: ["rule", "note"]),
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Short IDs for edit (1), remove (1+), or merge (2+)")]),
             ], required: ["product", "action"]),
             readOnly: false),
        tool(name: "manage_issue",
             description: "Add a local issue, mark issue(s) done/reopen, or start a feature plan from local issue(s).",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "action": prop("string", "Operation", enumValues: ["add", "done", "reopen", "plan"]),
                "title": prop("string", "Issue title (for add)"),
                "notes": prop("string", "Optional details (for add)"),
                "ids": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Issue ID prefixes (for done/reopen/plan)")]),
             ], required: ["product", "action"]),
             readOnly: false),
        tool(name: "add_product",
             description: "Add a project folder on this Mac to ForgeDeck as a product, so it can have plans, agents, and memory. Only when the user asked to add it. Reads project metadata only and changes nothing in the folder. A folder already added keeps its product; one whose Git repository belongs to a product joins that product. Returns the slug to use with the other tools. ForgeDeck must be open.",
             inputSchema: schema(properties: [
                "path": prop("string", "Full path of the project's folder, starting with / or ~/"),
                "name": prop("string", "Optional product name (default: the plugin, theme, repository, or folder name). Used only for a new product."),
                "group": prop("string", "Optional sidebar group (default Products). Used only for a new product."),
             ], required: ["path"]),
             readOnly: false, idempotent: true),
        tool(name: "submit_plan",
             description: "Validate and submit a structured feature plan (JSON) to a product's Plans tab, ready for review.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "plan_json": prop("string", "Plan JSON string matching ForgeDeck's plan schema (title, summary, steps, questions, risks)"),
                "brief": prop("string", "What the user asked for in their own words"),
                "agent": prop("string", "Optional agent name"),
             ], required: ["product", "plan_json"]),
             readOnly: false),
        tool(name: "control_plan",
             description: "Control a plan's lifecycle in ForgeDeck: start (approve a ready plan, or start the next task of an approved plan nothing runs), approve, start_task, pause, resume, restart, mark_done, send_back, critique, review, set_auto_continue, done, reopen, delete, or fix_checkpoint. Starting refuses when the plan names files missing from the checkout, unless force is set.",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "action": prop("string", "Action to perform", enumValues: ["start", "approve", "start_task", "pause", "resume", "restart", "mark_done", "send_back", "critique", "review", "set_auto_continue", "done", "reopen", "delete", "fix_checkpoint"]),
                "plan": prop("string", "Optional plan ID prefix or name"),
                "step": prop("string", "Optional step ID (for mark_done, send_back, review)"),
                "agent": prop("string", "Optional agent program (for start_task, critique)"),
                "model": prop("string", "Optional model for that agent, such as opus or sonnet; the agent's model for the product when left out"),
                "skip": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Step IDs to skip on approve")]),
                "auto_continue": prop("boolean", "Enable/disable auto-continue (set_auto_continue; also applied on start, approve, start_task)"),
                "force": prop("boolean", "Start even though the plan names files that are missing (start, approve, start_task)"),
                "review": prop("boolean", "Enable peer review on approve"),
                "note": prop("string", "Optional note on approve"),
                "answers": .object(["type": .string("object"), "additionalProperties": .object(["type": .string("string")]),
                                    "description": .string("On approve: answers to step questions, keyed \"<step>.<question number>\" like {\"2.1\": \"WCAG AAA\"}. Unanswered questions keep the agent's prediction.")]),
             ], required: ["product", "action"]),
             readOnly: false),
        tool(name: "edit_plan",
             description: "Edit a plan's steps (add, edit, remove, move), accept/dismiss critique findings, or update plan config (auto_continue, review, on_limit).",
             inputSchema: schema(properties: [
                "product": prop("string", "Product slug"),
                "action": prop("string", "Edit action", enumValues: ["add_step", "edit_step", "remove_step", "move_step", "accept_critique", "dismiss_critique", "config"]),
                "plan": prop("string", "Optional plan ID prefix or name"),
                "step": prop("string", "Step ID (for edit_step, remove_step, move_step)"),
                "title": prop("string", "Step title (for add_step, edit_step)"),
                "detail": prop("string", "Step detail (for add_step, edit_step)"),
                "offset": prop("integer", "Move offset (-1 up, 1 down) for move_step"),
                "after": prop("string", "add_step: insert right after this step ID"),
                "before": prop("string", "add_step: insert right before this step ID"),
                "position": prop("integer", "add_step: insert at this 1-based position; move_step: move to this 1-based position"),
                "finding": prop("integer", "1-based critique finding index (for accept_critique, dismiss_critique)"),
                "auto_continue": prop("boolean", "For config"),
                "review": prop("boolean", "For config"),
                "on_limit": prop("string", "For config", enumValues: ["switch", "wait", "ask", "default"]),
             ], required: ["product", "action"]),
             readOnly: false),
        tool(name: "sync_repos",
             description: "Inspect dirty/ahead/behind real Git repos (status), fetch all (fetch), or start/stop agent-driven Git sync (sync/stop). Non-Git folders are always skipped.",
             inputSchema: schema(properties: [
                "action": prop("string", "Operation", enumValues: ["status", "fetch", "sync", "stop"]),
                "product": prop("string", "Optional product slug (omit to sync all dirty/ahead/behind repos)"),
                "skip_failing_ci": prop("boolean", "Skip repositories with failing CI"),
             ], required: ["action"]),
             readOnly: false),
        tool(name: "control_queue",
             description: "Manage ForgeDeck's overnight plan queue: add, remove, start (now or at HH:MM), or stop.",
             inputSchema: schema(properties: [
                "action": prop("string", "Queue action", enumValues: ["add", "remove", "start", "stop"]),
                "product": prop("string", "Product slug (for add/remove)"),
                "plan": prop("string", "Optional plan ID prefix (for add/remove)"),
                "at": prop("string", "Optional HH:MM local start time (for start)"),
             ], required: ["action"]),
             readOnly: false),
        tool(name: "control_session",
             description: "Interact with a live terminal/agent session: send text/answer, send esc/ctrl-c/enter, switch_agent, start_agent, or close.",
             inputSchema: schema(properties: [
                "action": prop("string", "Session action", enumValues: ["send", "interrupt", "switch_agent", "start_agent", "close"]),
                "target": prop("string", "Terminal session ID prefix or product slug"),
                "text": prop("string", "Text to send (for send)"),
                "key": prop("string", "Key to send (for interrupt: esc, ctrl-c, enter)", enumValues: ["esc", "ctrl-c", "enter"]),
                "agent": prop("string", "Agent program (for switch_agent / start_agent)"),
                "model": prop("string", "Optional model for that agent, such as opus or sonnet; the agent's model for the product when left out"),
                "prompt": prop("string", "Optional initial prompt (for start_agent)"),
             ], required: ["action", "target"]),
             readOnly: false, destructive: true),
        tool(name: "run_approved_action",
             description: "Run an approved, non-production local action recipe (e.g. tests, build, Play), trigger a portfolio/product refresh, or ack/snooze an alert.",
             inputSchema: schema(properties: [
                "action": prop("string", "Operation", enumValues: ["run_recipe", "refresh", "ack_alert", "snooze_alert"]),
                "product": prop("string", "Product slug (for run_recipe or single-product refresh)"),
                "label": prop("string", "Approved recipe label (for run_recipe)"),
                "alert_id": prop("string", "Incident ID prefix (for ack_alert / snooze_alert)"),
                "hours": prop("number", "Snooze duration in hours (default 4)"),
             ], required: ["action"]),
             readOnly: false),
    ]

    // MARK: Tool Execution

    private func toolOK(_ text: String) -> JSONValue {
        .object([
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(false),
        ])
    }

    private func toolJSON<T: Encodable>(_ value: T) -> JSONValue {
        let text = (try? String(decoding: JSONCoding.encoder(pretty: true).encode(value), as: UTF8.self)) ?? "{}"
        return toolOK(text)
    }

    private func toolError(_ message: String) -> JSONValue {
        .object([
            "content": .array([.object(["type": .string("text"), "text": .string(message)])]),
            "isError": .bool(true),
        ])
    }

    private func callCLI(_ arguments: [String]) async -> (code: Int32, stdout: String, stderr: String) {
        let capture = CapturedOutput()
        let cli = CLI(store: store, io: capture.output)
        let code = await cli.run(arguments)
        return (code, capture.stdout, capture.stderr)
    }

    private func callIPC(_ method: String, params: [String: JSONValue] = [:]) -> Result<IPCResponse, RemoteIPC.Failure> {
        RemoteIPC.send(IPCRequest(method: method, params: params.isEmpty ? nil : params, source: "mcp"), location: store.location)
    }

    private func toolFromIPC(_ result: Result<IPCResponse, RemoteIPC.Failure>) -> JSONValue {
        let response: IPCResponse
        switch result {
        case .success(let r): response = r
        case .failure(let why): return toolError(why.message)
        }
        if response.ok {
            if let data = response.data { return toolJSON(data) }
            return toolOK(response.message ?? "OK")
        }
        return toolError(response.error ?? "Request failed.")
    }

    private func callTool(name: String, args: [String: JSONValue]) async -> JSONValue {
        switch name {
        case "list_products":
            let r = await callCLI(["list", "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "find_product":
            var cliArgs = ["find"]
            if let q = args["query"]?.stringValue, !q.trimmingCharacters(in: .whitespaces).isEmpty {
                cliArgs += q.split(separator: " ").map(String.init)
            }
            cliArgs.append("--json")
            let r = await callCLI(cliArgs)
            return (r.code == 0 || r.code == CLIExit.ambiguous) ? toolOK(r.stdout) : toolError(r.stderr.isEmpty ? r.stdout : r.stderr)

        case "get_work_status":
            let r = await callCLI(["status", "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "get_product_status":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let r = await callCLI(["status", slug, "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "get_product_context":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let write = args["write"]?.boolValue ?? true
            let r = await callCLI(write ? ["context", slug, "--write"] : ["context", slug])
            guard r.code == 0 else { return toolError(r.stderr) }
            if write {
                let path = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let content = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                return toolOK("Path: \(path)\n\n\(content)")
            }
            return toolOK(r.stdout)

        case "list_plans":
            if let slug = args["product"]?.stringValue, !slug.isEmpty {
                let r = await callCLI(["plan", "list", slug, "--json"])
                return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)
            }
            var cliArgs = ["plan", "list", "--all", "--json"]
            if let phase = args["phase"]?.stringValue, !phase.isEmpty { cliArgs += ["--phase", phase] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "get_attention":
            var cliArgs = ["attention", "--json"]
            if let wait = args["wait_seconds"]?.intValue, wait > 0 { cliArgs += ["--wait", "--timeout", String(min(300, wait))] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "get_plan":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            var cliArgs = ["plan", "show", slug]
            if let plan = args["plan"]?.stringValue, !plan.isEmpty { cliArgs.append(plan) }
            cliArgs.append("--json")
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "list_issues":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            var cliArgs = ["issue", "list", slug, "--json"]
            if args["include_done"]?.boolValue == true { cliArgs.append("--all") }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "list_memory":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let r = await callCLI(["memory", "list", slug, "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "list_secrets":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            var cliArgs = ["secret", "list", slug, "--json"]
            if let env = args["env"]?.stringValue, !env.isEmpty { cliArgs += ["--env", env] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_status":
            let r = await callCLI(["remote", "list", "--json"])
            guard r.code == 0 else { return toolError(r.stderr) }
            let status = await callCLI(["remote", "status"])
            return toolOK(status.stdout + "\n" + r.stdout)

        case "remote_open_product":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let r = await callCLI(["remote", "open", slug, "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_terminals":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let r = await callCLI(["remote", "terminals", slug, "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_create_plan":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            var cliArgs: [String]
            var temp: URL?
            defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
            if let raw = args["plan_json"]?.stringValue, !raw.isEmpty {
                let file = FileManager.default.temporaryDirectory.appending(path: "forgedeck-mcp-remote-plan-\(UUID().uuidString).json")
                do { try Data(raw.utf8).write(to: file) } catch { return toolError("Could not stage plan file: \(error.localizedDescription)") }
                temp = file
                cliArgs = ["remote", "plan", "add", slug, file.path]
                if let brief = args["brief"]?.stringValue, !brief.isEmpty { cliArgs += ["--brief", brief] }
            } else if let goal = args["goal"]?.stringValue, !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cliArgs = ["remote", "plan", "new", slug, goal]
                if args["unattended"]?.boolValue == true { cliArgs.append("--unattended") }
                else if args["start_when_ready"]?.boolValue == true { cliArgs.append("--start") }
            } else {
                return toolError("Give goal (the remote agent plans it) or plan_json (a finished plan).")
            }
            if let agent = args["agent"]?.stringValue, !agent.isEmpty { cliArgs += ["--agent", agent] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_control_plan":
            guard let slug = args["product"]?.stringValue, let action = args["action"]?.stringValue,
                  ["approve", "start", "pause", "resume", "restart"].contains(action) else { return toolError("Missing product or action") }
            var cliArgs = ["remote", "plan", action, slug]
            if let plan = args["plan"]?.stringValue, !plan.isEmpty { cliArgs.append(plan) }
            if args["auto_continue"]?.boolValue == true { cliArgs.append("--auto-continue") }
            if let agent = args["agent"]?.stringValue, !agent.isEmpty { cliArgs += ["--agent", agent] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_prompt":
            guard let slug = args["product"]?.stringValue, let prompt = args["prompt"]?.stringValue,
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return toolError("Missing product or prompt") }
            let to = args["to"]?.stringValue ?? "new"
            var cliArgs: [String]
            switch to {
            case "running":
                cliArgs = ["remote", "send", slug, prompt]
                if let terminal = args["terminal"]?.stringValue, !terminal.isEmpty { cliArgs += ["--terminal", terminal] }
            case "reply": cliArgs = ["remote", "reply", slug, prompt]
            default:
                cliArgs = ["remote", "prompt", slug, prompt]
                if let agent = args["agent"]?.stringValue, !agent.isEmpty { cliArgs += ["--agent", agent] }
                if let model = args["model"]?.stringValue, !model.isEmpty { cliArgs += ["--model", model] }
            }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_add_issue":
            guard let slug = args["product"]?.stringValue, let text = args["text"]?.stringValue else { return toolError("Missing product or text") }
            let r = await callCLI(["remote", "issue", slug, text])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "remote_transfer_product":
            guard let slug = args["product"]?.stringValue else { return toolError("Missing product") }
            let r = await callCLI(["remote", "transfer", slug])
            return r.code == 0 ? toolOK(r.stdout + (r.stderr.isEmpty ? "" : "\n" + r.stderr)) : toolError(r.stderr)

        case "remote_sync_secrets":
            var cliArgs = ["remote", "secrets", "push"] + (args["products"]?.stringArrayValue ?? [])
            if args["keep_existing"]?.boolValue == true { cliArgs.append("--keep") }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout + (r.stderr.isEmpty ? "" : "\n" + r.stderr)) : toolError(r.stderr)

        // Through the CLI, which falls back to the saved logs when the app cannot answer.
        case "list_terminals":
            var cliArgs = ["terminal", "list", "--json"]
            if let slug = args["product"]?.stringValue, !slug.isEmpty { cliArgs.insert(slug, at: 2) }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr.isEmpty ? r.stdout : r.stderr)

        case "read_terminal":
            guard let target = args["target"]?.stringValue else { return toolError("Missing target") }
            let lines = min(400, max(1, args["lines"]?.intValue ?? 60))
            let r = await callCLI(["terminal", "tail", target, "--lines", String(lines), "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr.isEmpty ? r.stdout : r.stderr)

        case "agent_access":
            var cliArgs = ["agents", "access"]
            if let agent = args["agent"]?.stringValue, !agent.isEmpty {
                guard let access = args["access"]?.stringValue else { return toolError("Give access with agent.") }
                cliArgs += [agent, access]
            }
            cliArgs.append("--json")
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr.isEmpty ? r.stdout : r.stderr)

        case "watch_terminal":
            guard let target = args["target"]?.stringValue else { return toolError("Missing target") }
            let wait = min(300, max(5, args["wait_seconds"]?.intValue ?? 120))
            let r = await callCLI(["terminal", "watch", target, "--json", "--timeout", String(wait)])
            if r.code == 2 { return toolOK(r.stdout.isEmpty ? "{\"timedOut\": true, \"lines\": []}" : r.stdout) }
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr.isEmpty ? r.stdout : r.stderr)

        case "reply_to_agent":
            guard let target = args["target"]?.stringValue else { return toolError("Missing target") }
            var params: [String: JSONValue] = ["session": .string(target), "product": .string(target)]
            if let answer = args["answer"]?.stringValue { params["answer"] = .string(answer) }
            if args["escape"]?.boolValue == true { params["escape"] = .bool(true) }
            return toolFromIPC(callIPC("terminal.reply", params: params))

        case "list_alerts":
            var cliArgs = ["alerts", "--json"]
            if let slug = args["product"]?.stringValue { cliArgs += ["--product", slug] }
            if args["include_resolved"]?.boolValue == true { cliArgs.append("--all") }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "get_usage":
            let r = await callCLI(["usage", "--json"])
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "manage_memory":
            guard let slug = args["product"]?.stringValue, let action = args["action"]?.stringValue else {
                return toolError("Missing product or action")
            }
            var cliArgs = ["memory", action, slug]
            let ids = args["ids"]?.stringArrayValue ?? []
            let text = args["text"]?.stringValue ?? ""
            switch action {
            case "add":
                guard !text.isEmpty else { return toolError("Missing text") }
                cliArgs.append(text)
            case "edit":
                guard let id = ids.first else { return toolError("Missing id") }
                cliArgs.append(id)
                if !text.isEmpty { cliArgs.append(text) }
            case "remove":
                guard !ids.isEmpty else { return toolError("Missing ids") }
                cliArgs += ids
            case "merge":
                guard ids.count >= 2, !text.isEmpty else { return toolError("Merge requires at least 2 ids and text") }
                cliArgs += ids + ["--into", text]
            default:
                return toolError("Unknown memory action: \(action)")
            }
            if let kind = args["kind"]?.stringValue { cliArgs += ["--kind", kind] }
            cliArgs.append("--json")
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "manage_issue":
            guard let slug = args["product"]?.stringValue, let action = args["action"]?.stringValue else {
                return toolError("Missing product or action")
            }
            if action == "add" {
                guard let title = args["title"]?.stringValue, !title.isEmpty else { return toolError("Missing title") }
                var cliArgs = ["issue", "add", slug, title]
                if let notes = args["notes"]?.stringValue, !notes.isEmpty { cliArgs += ["--notes", notes] }
                cliArgs.append("--json")
                let r = await callCLI(cliArgs)
                return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)
            }
            let ids = args["ids"]?.stringArrayValue ?? []
            guard !ids.isEmpty else { return toolError("Missing issue ids") }
            let method = action == "plan" ? "issue.plan" : "issue.done"
            var params: [String: JSONValue] = ["product": .string(slug), "ids": .array(ids.map(JSONValue.string))]
            if action != "plan" { params["done"] = .bool(action == "done") }
            return toolFromIPC(callIPC(method, params: params))

        case "add_product":
            guard let path = args["path"]?.stringValue else { return toolError("Missing path") }
            var params: [String: JSONValue] = ["path": .string(path)]
            if let name = args["name"]?.stringValue { params["name"] = .string(name) }
            if let group = args["group"]?.stringValue { params["group"] = .string(group) }
            return toolFromIPC(callIPC(FolderImport.ipcMethod, params: params))

        case "submit_plan":
            guard let slug = args["product"]?.stringValue, let rawJSON = args["plan_json"]?.stringValue else {
                return toolError("Missing product or plan_json")
            }
            let temp = FileManager.default.temporaryDirectory.appending(path: "forgedeck-mcp-plan-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try Data(rawJSON.utf8).write(to: temp)
            } catch {
                return toolError("Could not stage plan file: \(error.localizedDescription)")
            }
            var cliArgs = ["plan", "add", slug, temp.path, "--json"]
            if let brief = args["brief"]?.stringValue, !brief.isEmpty { cliArgs += ["--brief", brief] }
            if let agent = args["agent"]?.stringValue, !agent.isEmpty { cliArgs += ["--agent", agent] }
            let r = await callCLI(cliArgs)
            return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)

        case "control_plan":
            guard let slug = args["product"]?.stringValue, let action = args["action"]?.stringValue else {
                return toolError("Missing product or action")
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if let plan = args["plan"]?.stringValue { params["plan"] = .string(plan) }
            if let step = args["step"]?.stringValue { params["step"] = .string(step) }
            if let agent = args["agent"]?.stringValue { params["agent"] = .string(agent) }
            if let model = args["model"]?.stringValue { params["model"] = .string(model) }
            if let skip = args["skip"] { params["skip"] = skip }
            if let ac = args["auto_continue"]?.boolValue {
                params["autoContinue"] = .bool(ac)
                params["enabled"] = .bool(ac)
            }
            if let rev = args["review"]?.boolValue { params["review"] = .bool(rev) }
            if args["force"]?.boolValue == true { params["force"] = .bool(true) }
            if let note = args["note"]?.stringValue { params["note"] = .string(note) }
            if let given = args["answers"]?.objectValue, !given.isEmpty {
                var answers: [String: JSONValue] = [:]
                for case let (ref, .string(text)) in given {
                    guard let parsed = FeaturePlans.answerArgument("\(ref)=\(text)") else {
                        return toolError("Answer keys look like \"2.1\" (step 2, question 1). get_plan lists the questions.")
                    }
                    answers[parsed.key] = .string(parsed.answer)
                }
                params["answers"] = .object(answers)
            }
            if action == "done" || action == "reopen" {
                params["done"] = .bool(action == "done")
                return toolFromIPC(callIPC("plan.done", params: params))
            }
            return toolFromIPC(callIPC("plan.\(action)", params: params))

        case "edit_plan":
            guard let slug = args["product"]?.stringValue, let action = args["action"]?.stringValue else {
                return toolError("Missing product or action")
            }
            var params: [String: JSONValue] = ["product": .string(slug)]
            if let plan = args["plan"]?.stringValue { params["plan"] = .string(plan) }
            if let step = args["step"]?.stringValue { params["step"] = .string(step) }
            if let title = args["title"]?.stringValue { params["title"] = .string(title) }
            if let detail = args["detail"]?.stringValue { params["detail"] = .string(detail) }
            if let offset = args["offset"]?.intValue { params["offset"] = .int(offset) }
            if let after = args["after"]?.stringValue { params["after"] = .string(after) }
            if let before = args["before"]?.stringValue { params["before"] = .string(before) }
            if let position = args["position"]?.intValue { params["position"] = .int(position) }
            if let finding = args["finding"]?.intValue { params["finding"] = .int(finding) }
            if let ac = args["auto_continue"]?.boolValue { params["autoContinue"] = .bool(ac) }
            if let rev = args["review"]?.boolValue { params["review"] = .bool(rev) }
            if let onLimit = args["on_limit"]?.stringValue { params["onLimit"] = .string(onLimit) }
            let ipcMethod: String
            switch action {
            case "add_step": ipcMethod = "plan.step.add"
            case "edit_step": ipcMethod = "plan.step.edit"
            case "remove_step": ipcMethod = "plan.step.remove"
            case "move_step": ipcMethod = "plan.step.move"
            case "accept_critique": ipcMethod = "plan.critique.accept"
            case "dismiss_critique": ipcMethod = "plan.critique.dismiss"
            case "config": ipcMethod = "plan.config"
            default: return toolError("Unknown edit_plan action: \(action)")
            }
            return toolFromIPC(callIPC(ipcMethod, params: params))

        case "sync_repos":
            guard let action = args["action"]?.stringValue else { return toolError("Missing action") }
            if action == "status" {
                let r = await callCLI(["git", "status", "--json"])
                return r.code == 0 ? toolOK(r.stdout) : toolError(r.stderr)
            }
            if action == "fetch" {
                return toolFromIPC(callIPC("git.fetch_all"))
            }
            var params: [String: JSONValue] = [:]
            if action == "stop" { params["stop"] = .bool(true) }
            if let slug = args["product"]?.stringValue { params["product"] = .string(slug) }
            if let skipCI = args["skip_failing_ci"]?.boolValue { params["skipFailingCI"] = .bool(skipCI) }
            return toolFromIPC(callIPC("git.sync", params: params))

        case "control_queue":
            guard let action = args["action"]?.stringValue else { return toolError("Missing action") }
            var params: [String: JSONValue] = [:]
            if let slug = args["product"]?.stringValue { params["product"] = .string(slug) }
            if let plan = args["plan"]?.stringValue { params["plan"] = .string(plan) }
            if let at = args["at"]?.stringValue { params["at"] = .string(at) }
            return toolFromIPC(callIPC("queue.\(action)", params: params))

        case "control_session":
            guard let action = args["action"]?.stringValue, let target = args["target"]?.stringValue else {
                return toolError("Missing action or target")
            }
            switch action {
            case "send":
                guard let text = args["text"]?.stringValue else { return toolError("Missing text") }
                return toolFromIPC(callIPC("terminal.send", params: ["session": .string(target), "product": .string(target), "text": .string(text)]))
            case "interrupt":
                let key = args["key"]?.stringValue ?? "esc"
                return toolFromIPC(callIPC("terminal.send", params: ["session": .string(target), "product": .string(target), "key": .string(key)]))
            case "switch_agent":
                guard let agent = args["agent"]?.stringValue else { return toolError("Missing agent") }
                return toolFromIPC(callIPC("task.switch_agent", params: ["product": .string(target), "agent": .string(agent)].merging(args["model"]?.stringValue.map { ["model": JSONValue.string($0)] } ?? [:]) { a, _ in a }))
            case "start_agent":
                var params: [String: JSONValue] = ["product": .string(target)]
                if let agent = args["agent"]?.stringValue { params["agent"] = .string(agent) }
                if let model = args["model"]?.stringValue { params["model"] = .string(model) }
                if let prompt = args["prompt"]?.stringValue { params["prompt"] = .string(prompt) }
                return toolFromIPC(callIPC("agent.start", params: params))
            case "close":
                return toolFromIPC(callIPC("terminal.close", params: ["session": .string(target), "product": .string(target)]))
            default:
                return toolError("Unknown session action: \(action)")
            }

        case "run_approved_action":
            guard let action = args["action"]?.stringValue else { return toolError("Missing action") }
            switch action {
            case "run_recipe":
                guard let slug = args["product"]?.stringValue, let label = args["label"]?.stringValue else {
                    return toolError("Missing product or label")
                }
                return toolFromIPC(callIPC("action.run", params: ["product": .string(slug), "label": .string(label)]))
            case "refresh":
                var params: [String: JSONValue] = [:]
                if let slug = args["product"]?.stringValue { params["product"] = .string(slug) }
                return toolFromIPC(callIPC("refresh", params: params))
            case "ack_alert":
                guard let id = args["alert_id"]?.stringValue else { return toolError("Missing alert_id") }
                return toolFromIPC(callIPC("alerts.ack", params: ["id": .string(id)]))
            case "snooze_alert":
                guard let id = args["alert_id"]?.stringValue else { return toolError("Missing alert_id") }
                var params: [String: JSONValue] = ["id": .string(id)]
                if let h = args["hours"]?.doubleValue { params["hours"] = .double(h) }
                return toolFromIPC(callIPC("alerts.snooze", params: params))
            default:
                return toolError("Unknown action: \(action)")
            }

        default:
            return toolError("Unknown tool: \(name)")
        }
    }

    // MARK: Resources

    private func listResources() -> [JSONValue] {
        var out: [JSONValue] = [
            .object([
                "uri": .string("forgedeck://status"),
                "name": .string("Portfolio Work Status"),
                "description": .string("Live status of active plans, agent sessions, queue, and usage"),
                "mimeType": .string("application/json"),
            ]),
            .object([
                "uri": .string("forgedeck://products"),
                "name": .string("ForgeDeck Products"),
                "description": .string("Index of all tracked products"),
                "mimeType": .string("application/json"),
            ]),
        ]
        if let portfolio = try? store.loadPortfolio() {
            for product in portfolio.products where !product.isDemo && !product.isArchived {
                out.append(.object([
                    "uri": .string("forgedeck://product/\(product.slug)/memory"),
                    "name": .string("\(product.name) Memory"),
                    "description": .string("Rules and notes for \(product.name)"),
                    "mimeType": .string("application/json"),
                ]))
            }
        }
        return out
    }

    private func readResource(uri: String) -> Result<JSONValue, RPCError> {
        guard let portfolio = try? store.loadPortfolio() else {
            return .failure(RPCError(code: -32000, message: "Could not load portfolio"))
        }
        let mime: String
        let text: String
        if uri == "forgedeck://status" {
            let work = WorkStatus.make(portfolio: portfolio, overseer: OverseerStatus.read(store.location))
            mime = "application/json"
            text = (try? String(decoding: JSONCoding.encoder(pretty: true).encode(work), as: UTF8.self)) ?? "{}"
        } else if uri == "forgedeck://products" {
            let cache = store.loadCache()
            let rows = portfolio.products.map { product in
                CLI.ProductRow(slug: product.slug, name: product.name, group: product.group, lifecycle: product.lifecycle.rawValue,
                               status: ProductStatus.badge(product, cache: cache).label, checkouts: product.checkouts.count,
                               repositories: product.repositories.count, environments: product.environments.map(\.name), demo: product.isDemo)
            }
            mime = "application/json"
            text = (try? String(decoding: JSONCoding.encoder(pretty: true).encode(rows), as: UTF8.self)) ?? "[]"
        } else if uri.hasPrefix("forgedeck://product/") {
            let parts = uri.dropFirst("forgedeck://product/".count).split(separator: "/").map(String.init)
            guard parts.count == 2, let product = portfolio.product(slug: parts[0]) else {
                return .failure(RPCError(code: -32002, message: "Resource not found: \(uri)"))
            }
            switch parts[1] {
            case "memory":
                mime = "application/json"
                let notes = ProductMemory.sorted(product.memory ?? [])
                text = (try? String(decoding: JSONCoding.encoder(pretty: true).encode(notes), as: UTF8.self)) ?? "[]"
            case "context":
                mime = "text/markdown"
                text = AgentPrograms.contextFile(for: product, cache: store.loadCache())
            default:
                return .failure(RPCError(code: -32002, message: "Resource not found: \(uri)"))
            }
        } else {
            return .failure(RPCError(code: -32002, message: "Unknown resource URI: \(uri)"))
        }
        return .success(.object([
            "contents": .array([.object([
                "uri": .string(uri),
                "mimeType": .string(mime),
                "text": .string(text),
            ])]),
        ]))
    }
}

extension CLI {
    func runMCPServer() async -> Int32 {
        await ForgeDeckMCPServer(store: store).runStdio()
    }
}
