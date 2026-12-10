import Foundation
import Testing
@testable import ForgeDeckKit

@Suite("Remote IPC, Extended CLI, and MCP Server")
struct RemoteControlTests {
    private func makeTestStore() throws -> (StoreLocation, PortfolioStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "forgedeck-remote-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let location = StoreLocation(directory: dir)
        let store = PortfolioStore(location: location)

        let checkoutDir = dir.appending(path: "checkout", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: checkoutDir, withIntermediateDirectories: true)

        var product = Product(name: "Alpha App", group: "Products")
        product.slug = "alpha-app"
        var checkout = LocalCheckout()
        checkout.name = "alpha-app"
        checkout.path = checkoutDir.path
        product.checkouts = [checkout]
        var plan = FeaturePlan(request: "Add dark mode")
        plan.title = "Dark Mode"
        plan.summary = "Add system dark mode support"
        plan.phase = .ready
        plan.steps = [FeaturePlan.Step(id: "1", title: "Add theme tokens", detail: "Define light/dark tokens")]
        product.plans = [plan]

        var portfolio = Portfolio()
        portfolio.products = [product]
        try store.save(portfolio)
        return (location, store, checkoutDir)
    }

    @Test("IPCServer and RemoteIPC.call round-trip JSON payloads")
    func ipcRoundTrip() throws {
        let (location, _, _) = try makeTestStore()
        defer { try? FileManager.default.removeItem(at: location.directory) }

        let server = IPCServer(location: location) { request in
            if request.method == "ping" {
                return .success("pong", data: .object(["echo": request.params?["val"] ?? .null]))
            }
            return .failure("unknown method")
        }
        try server.start()
        defer { server.stop() }

        let ok = RemoteIPC.call(IPCRequest(method: "ping", params: ["val": .string("hello")]), location: location)
        #expect(ok?.ok == true)
        #expect(ok?.message == "pong")
        #expect(ok?.data?["echo"]?.stringValue == "hello")

        let fail = RemoteIPC.call(IPCRequest(method: "nope"), location: location)
        #expect(fail?.ok == false)
        #expect(fail?.error == "unknown method")
    }

    @Test("ForgeDeckMCPServer handles initialize, tools/list, resources, and tools/call")
    func mcpServerProtocol() async throws {
        let (location, store, _) = try makeTestStore()
        defer { try? FileManager.default.removeItem(at: location.directory) }

        let server = ForgeDeckMCPServer(store: store)

        // Initialize
        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#.utf8)
        let initReply = try #require(await server.handleLine(initReq))
        let initObj = try JSONCoding.decoder().decode(JSONValue.self, from: initReply)
        #expect(initObj["result"]?["serverInfo"]?["name"]?.stringValue == "forgedeck")

        // Notification returns nil
        let notif = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(await server.handleLine(notif) == nil)

        // tools/list
        let listReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
        let listReply = try #require(await server.handleLine(listReq))
        let listObj = try JSONCoding.decoder().decode(JSONValue.self, from: listReply)
        let tools = try #require(listObj["result"]?["tools"]?.arrayValue)
        #expect(tools.count >= 18)

        // tools/call: list_products
        let callReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_products","arguments":{}}}"#.utf8)
        let callReply = try #require(await server.handleLine(callReq))
        let callObj = try JSONCoding.decoder().decode(JSONValue.self, from: callReply)
        #expect(callObj["result"]?["isError"]?.boolValue == false)
        let text = callObj["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("alpha-app"))

        // tools/call: get_plan
        let planReq = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_plan","arguments":{"product":"alpha-app"}}}"#.utf8)
        let planReply = try #require(await server.handleLine(planReq))
        let planObj = try JSONCoding.decoder().decode(JSONValue.self, from: planReply)
        #expect(planObj["result"]?["isError"]?.boolValue == false)
        let planText = planObj["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(planText.contains("Dark Mode"))

        // resources/read
        let resReq = Data(#"{"jsonrpc":"2.0","id":5,"method":"resources/read","params":{"uri":"forgedeck://products"}}"#.utf8)
        let resReply = try #require(await server.handleLine(resReq))
        let resObj = try JSONCoding.decoder().decode(JSONValue.self, from: resReply)
        let resText = resObj["result"]?["contents"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(resText.contains("alpha-app"))
    }

    @Test("Extended CLI commands: plan show, alerts, terminal list via IPC, and ForgeRemote .mcp.json")
    func extendedCLIAndRemoteWorkspace() async throws {
        let (location, store, checkoutDir) = try makeTestStore()
        defer { try? FileManager.default.removeItem(at: location.directory) }

        let cap1 = CapturedOutput()
        let cli1 = CLI(store: store, io: cap1.output)
        let code1 = await cli1.run(["plan", "show", "alpha-app"])
        #expect(code1 == CLIExit.ok)
        #expect(cap1.stdout.contains("Dark Mode"))
        #expect(cap1.stdout.contains("Add theme tokens"))

        let cap2 = CapturedOutput()
        let cli2 = CLI(store: store, io: cap2.output)
        let code2 = await cli2.run(["alerts", "--json"])
        #expect(code2 == CLIExit.ok)
        let alertsVal = try JSONCoding.decoder().decode(JSONValue.self, from: Data(cap2.stdout.utf8))
        #expect(alertsVal.arrayValue?.isEmpty == true)

        // Live IPC terminal.list
        let server = IPCServer(location: location) { req in
            if req.method == "terminal.list" {
                return .success(data: .array([.object([
                    "shortID": .string("abcd1234"),
                    "state": .string("Working"),
                    "kind": .string("agent"),
                    "title": .string("Claude · Alpha App"),
                    "isPaused": .bool(false),
                ])]))
            }
            return .failure("unhandled")
        }
        try server.start()
        defer { server.stop() }

        let cap3 = CapturedOutput()
        let cli3 = CLI(store: store, io: cap3.output)
        let code3 = await cli3.run(["terminal", "list"])
        #expect(code3 == CLIExit.ok)
        #expect(cap3.stdout.contains("abcd1234"))
        #expect(cap3.stdout.contains("Claude · Alpha App"))

        // ForgeRemoteWorkspace writes .mcp.json
        let portfolio = try store.loadPortfolio()
        let workspace = ForgeRemoteWorkspace(store: location)
        _ = try workspace.write(portfolio: portfolio, context: ContextLocation(store: location), cli: "/usr/local/bin/forgedeck")
        let mcpText = try String(contentsOf: workspace.mcpConfigFile, encoding: .utf8)
        #expect(mcpText.contains("mcp-server"))
        #expect(mcpText.contains("forgedeck"))

        // AgentFiles.fastStamps picks up .forgedeck/skills.json
        let product = portfolio.products[0]
        let before = AgentFiles.fastStamps(product)
        let fdDir = checkoutDir.appending(path: ".forgedeck", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fdDir, withIntermediateDirectories: true)
        try Data(#"{"skills":[]}"#.utf8).write(to: fdDir.appending(path: "skills.json"))
        let after = AgentFiles.fastStamps(product)
        #expect(AgentFiles.changed(from: before, to: after).contains(SkillSuggestions.relativePath))
    }

    @Test("Portfolio plan list --all, attention rollup, git status, and AutoHelper safety & report")
    func attentionPlanAllGitAndAutoHelper() async throws {
        let (location, store, checkoutDir) = try makeTestStore()
        defer { try? FileManager.default.removeItem(at: location.directory) }

        // plan list --all --phase ready
        let capAll = CapturedOutput()
        let cli = CLI(store: store, io: capAll.output)
        #expect(await cli.run(["plan", "list", "--all", "--phase", "ready"]) == CLIExit.ok)
        #expect(capAll.stdout.contains("Dark Mode"))

        // attention rollup surfaces the ready plan
        let capAtt = CapturedOutput()
        let cliAtt = CLI(store: store, io: capAtt.output)
        #expect(await cliAtt.run(["attention", "--json"]) == CLIExit.ok)
        #expect(capAtt.stdout.contains("plan_ready"))
        #expect(capAtt.stdout.contains("Dark Mode"))

        // git status skips non-repo checkout cleanly
        let capGit = CapturedOutput()
        let cliGit = CLI(store: store, io: capGit.output)
        #expect(await cliGit.run(["git", "status"]) == CLIExit.ok)
        #expect(capGit.stdout.contains("clean and up to date"))

        // AutoHelper safety boundary & report round-trip
        #expect(AutoHelper.requiresHuman("Please enter your API key to continue") != nil)
        #expect(AutoHelper.requiresHuman("Should we deploy to production now?") != nil)
        #expect(AutoHelper.requiresHuman("Can you run the unit tests and check if the build passes?") == nil)

        let portfolio = try store.loadPortfolio()
        let plan = try #require(portfolio.products[0].plans?.first)
        let runID = UUID()
        let rel = AutoHelper.reportRelativePath(plan: plan, run: runID, round: 1)
        let reportURL = checkoutDir.appending(path: rel)
        try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let report = AutoHelper.Report(action: .answer, text: "Ran swift test: all 720 tests passed.", summary: "Verified tests pass")
        try JSONCoding.encoder(pretty: true).encode(report).write(to: reportURL)

        let loaded = try #require(AutoHelper.readReport(plan: plan, run: runID, round: 1, folder: checkoutDir.path))
        #expect(loaded.action == .answer)
        #expect(AutoHelper.replyLine(loaded, helper: "codex").contains("Verified") == false)
        #expect(AutoHelper.replyLine(loaded, helper: "codex").contains("720 tests passed"))
        AutoHelper.removeReport(plan: plan, run: runID, round: 1, folder: checkoutDir.path)
        #expect(AutoHelper.readReport(plan: plan, run: runID, round: 1, folder: checkoutDir.path) == nil)
    }
}
