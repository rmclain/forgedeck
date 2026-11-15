import AppKit
import ForgeDeckKit

/// Self-test for agents: runs the app's real functions on a temporary data folder,
/// prints PASS or FAIL per check, and quits with exit code 0 or 1 (tools/selftest.sh).
@MainActor
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    static var exitCode: Int32 = 0
    private static var failures = 0
    private static var count = 0

    static func runIfRequested(model: AppModel) {
        guard requested else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        guard StoreLocation.isOverridden() else {
            print("SELFTEST refused: set FORGEDECK_HOME to a folder in /tmp")
            finish(code: 1)
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            check("first launch has no products", model.products.isEmpty)
            model.addDemo(count: 3)
            check("Add 3 Demo Products adds three", model.products.count == 3)
            check("every demo product is marked Demo", model.products.allSatisfy(\.isDemo))
            check("demo evidence comes from fixtures", model.cache.deployments.allSatisfy { $0.provenance.isDemo && $0.provenance.source == .fixture })
            model.addDemo(count: 3)
            check("adding the demo twice does not duplicate", model.products.count == 3)
            model.saveNow()
            let reloaded = try? model.store.loadPortfolio()
            check("products survive a restart", reloaded?.products.count == 3)

            // A real repository in a folder with spaces and an apostrophe.
            let root = model.store.location.directory.appending(path: "it's a repo dir", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let git = URL(fileURLWithPath: "/usr/bin/git")
            let runner = SystemProcessRunner()
            for arguments in [["init", "-q", "-b", "main"], ["-c", "user.email=t@example.com", "-c", "user.name=T", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "first"]] {
                _ = try? await runner.run(ProcessRequest(executable: git, arguments: arguments, workingDirectory: root))
            }
            try? "{\"scripts\":{\"test\":\"true\"}}".write(to: root.appending(path: "package.json"), atomically: true, encoding: .utf8)
            if let project = ProjectDiscovery().inspect(root) {
                let proposals = ImportPlanner.plan([project], portfolio: model.portfolio)
                let ids = model.applyImport(proposals, group: "Test")
                check("a local folder imports as one product", ids.count == 1 && model.products.count == 4)
                await model.refreshLocal()
                let product = model.product(ids.first)
                let state = product?.primaryCheckout.flatMap { model.cache.git[$0.id] }
                check("the branch is read from the checkout", state?.branch == "main", state?.branch ?? "nil")
                check("an untracked file shows as uncommitted work", state?.isDirty == true)
                check("a detected test command becomes an unapproved suggestion", product?.recipes.contains { !$0.isApproved && $0.isSuggested } == true)
                let again = ImportPlanner.plan([project], portfolio: model.portfolio)
                if case .refresh = again.first?.action { check("scanning again refreshes instead of duplicating", true) } else { check("scanning again refreshes instead of duplicating", false) }
                if let product, let checkout = product.primaryCheckout {
                    let script = TerminalLauncher.script(directory: checkout.path, command: ["/bin/pwd"])
                    check("the launch script quotes the apostrophe", script.contains("'\\''"))
                }
            } else {
                check("a local folder imports as one product", false, "inspect returned nil")
            }

            let github = model.addRepository(RepositoryURL.parse("https://github.com/example/widget")!, original: "https://github.com/example/widget", group: "Test")
            check("a GitHub URL adds a product with no checkout", github.hasRemote && !github.hasLocal)
            let server = model.addServer(alias: "test-host", name: "Box", group: "Test", tier: .production)
            check("an SSH host adds a product with a production environment", server.environment(tier: .production)?.sshHosts.first?.alias == "test-host")

            // Scoped secrets.
            if let product = model.products.first(where: { !$0.isDemo && $0.hasLocal }) {
                model.update(product.id) { $0.environments.append(ProductEnvironment(name: "Production", tier: .production)) }
                let current = model.product(product.id)!
                var dev = VariableDraft()
                dev.key = "API_TOKEN"
                dev.value = "dev-selftest-value"
                dev.scope = .environment(product: current.id, environment: current.environment(tier: .development)!.id)
                dev.allowedTiers = [.development]
                var prod = dev
                prod.id = UUID()
                prod.value = "prod-selftest-value"
                prod.scope = .environment(product: current.id, environment: current.environment(tier: .production)!.id)
                prod.allowedTiers = [.production]
                check("a development secret saves", model.saveVariable(dev) == nil)
                check("a production secret saves", model.saveVariable(prod) == nil)
                model.saveNow()
                let files = [model.store.location.portfolioURL, model.store.location.cacheURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
                check("no secret value is in the saved files", !files.contains("selftest-value"))
                let resolved = model.resolved(for: model.product(product.id)!, tier: .development)
                check("development resolves its own token", resolved.first { $0.key == "API_TOKEN" }?.state == .direct)
                let export = (try? PortfolioExporter.export(model.portfolio)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                check("the export holds no secret value", !export.contains("selftest-value") && export.contains("API_TOKEN"))
            }
            check("the palette never lists a secret", !model.paletteCommands {}.contains { $0.label.contains("selftest-value") })
            model.removeDemo()
            check("removing the demo leaves real products", !model.hasDemo && model.products.count == 3)

            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        if !ok { failures += 1 }
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    static func finish(code: Int32) {
        exitCode = code
        NSApp.terminate(nil)
    }
}
