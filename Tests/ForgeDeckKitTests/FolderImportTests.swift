import Foundation
import Testing
@testable import ForgeDeckKit

@Suite("Adding a folder by request")
struct FolderImportTests {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: "forgedeck-folder-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home.appending(path: "Projects/alpha"), withIntermediateDirectories: true)
        try Data(#"{"name": "alpha"}"#.utf8).write(to: home.appending(path: "Projects/alpha/package.json"))
        return home
    }

    private func refusal(_ path: String, _ portfolio: Portfolio, _ home: URL, data: URL? = nil) -> String? {
        do { _ = try FolderImport.plan(path: path, portfolio: portfolio, home: home, dataFolder: data); return nil } catch { return (error as? FolderImport.Refused)?.message }
    }

    @Test("A new folder becomes a product, and the same folder again is only read again")
    func newThenKnown() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var portfolio = Portfolio()
        let proposal = try FolderImport.plan(path: "~/Projects/alpha", portfolio: portfolio, home: home)
        #expect(proposal.action == .createProduct)
        let id = try #require(ImportPlanner.apply([proposal], to: &portfolio).first)

        let link = home.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home.appending(path: "Projects/alpha"))
        for path in [home.path + "/Projects/alpha/", home.path + "/Projects/../Projects/alpha", link.path] {
            let again = try FolderImport.plan(path: path, portfolio: portfolio, home: home)
            guard case .refresh(let product, _) = again.action else { Issue.record("\(path) would be added twice"); continue }
            #expect(product == id)
            ImportPlanner.apply([again], to: &portfolio)
        }
        #expect(portfolio.products.count == 1)
        #expect(portfolio.products[0].checkouts.count == 1)
    }

    @Test("A folder without project files is still added when asked for by name")
    func plainFolder() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appending(path: "Projects/blood-app"), withIntermediateDirectories: true)
        let proposal = try FolderImport.plan(path: "~/Projects/blood-app", portfolio: Portfolio(), home: home)
        #expect(proposal.action == .createProduct)
        #expect(proposal.project.name == "blood-app")
    }

    @Test("Folders that are not one project are refused with the reason")
    func refusals() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var portfolio = Portfolio()
        ImportPlanner.apply([try FolderImport.plan(path: "~/Projects/alpha", portfolio: portfolio, home: home)], to: &portfolio)
        let data = home.appending(path: "Data")
        try FileManager.default.createDirectory(at: data.appending(path: "context"), withIntermediateDirectories: true)

        #expect(refusal("", portfolio, home)?.contains("path") == true)
        #expect(refusal("Projects/alpha", portfolio, home)?.contains("relative") == true)
        #expect(refusal("~/Projects/none", portfolio, home)?.contains("no folder") == true)
        #expect(refusal("~/Projects/alpha/package.json", portfolio, home)?.contains("is a file") == true)
        #expect(refusal("/", portfolio, home) != nil)
        #expect(refusal("~", portfolio, home) != nil)
        #expect(refusal("/usr/bin", portfolio, home)?.contains("system folder") == true)
        #expect(refusal("~/Projects", portfolio, home)?.contains("alpha") == true)
        #expect(refusal(data.path + "/context", portfolio, home, data: data)?.contains("belongs to") == true)
    }

    @Test("Names and groups are one trimmed line of at most 80 characters")
    func labels() throws {
        #expect(try FolderImport.label("  Site\nForge ", what: "name") == "Site Forge")
        #expect(try FolderImport.label("  ", what: "name") == nil)
        #expect(throws: FolderImport.Refused.self) { try FolderImport.label(String(repeating: "a", count: 81), what: "name") }
    }

    @Test("MCP lists add_product, and says so when the app is closed; a paired Mac may not ask for it")
    func tool() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let names = ForgeDeckMCPServer.toolDefinitions.compactMap { $0["name"]?.stringValue }
        #expect(names.contains("add_product"))
        #expect(Set(names).count == names.count)
        #expect(RemoteAccess.allCases.allSatisfy { !$0.allowed.contains(FolderImport.ipcMethod) })

        let location = StoreLocation(directory: home.appending(path: "Data"))
        let server = ForgeDeckMCPServer(store: PortfolioStore(location: location))
        let call = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_product","arguments":{"path":"/tmp/x"}}}"#.utf8)
        let reply = try JSONCoding.decoder().decode(JSONValue.self, from: try #require(await server.handleLine(call)))
        #expect(reply["result"]?["isError"]?.boolValue == true)

        // With the app listening, the request reaches it with the path, name and group.
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let app = IPCServer(location: location) { request in
            guard request.method == FolderImport.ipcMethod, request.source == "mcp", request.params?["path"]?.stringValue == "/tmp/x" else { return .failure("wrong request") }
            return .success(data: .object(["slug": .string("x")]))
        }
        try app.start()
        defer { app.stop() }
        let live = try JSONCoding.decoder().decode(JSONValue.self, from: try #require(await server.handleLine(call)))
        #expect(live["result"]?["isError"]?.boolValue == false)
        #expect(live["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("\"x\"") == true)
    }

    @Test("The command line sends the folder, name and group, and makes a relative folder full")
    func commandLine() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let location = StoreLocation(directory: home.appending(path: "Data"))
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let app = IPCServer(location: location) { request in
            let p = request.params ?? [:]
            return .success("\(request.method)|\(p["path"]?.stringValue ?? "")|\(p["name"]?.stringValue ?? "")|\(p["group"]?.stringValue ?? "")")
        }
        try app.start()
        defer { app.stop() }
        let capture = CapturedOutput()
        let cli = CLI(store: PortfolioStore(location: location), io: capture.output)
        #expect(await cli.run(["product", "add", "thing", "--name", "My Thing", "--group", "Tools"]) == CLIExit.ok)
        #expect(capture.stdout.contains("product.add|\(FileManager.default.currentDirectoryPath)/thing|My Thing|Tools"))
        #expect(await cli.run(["product", "add"]) == CLIExit.usage)
    }
}
