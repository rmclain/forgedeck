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
            print("SELFTEST refused: set FORGEDECK_HOME to a temporary folder")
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
                // Secrets for agents: several fields in one secret, a value moved from the settings file, a secret
                // an agent stored through `secret put`, and a token shared with chosen products.
                var aws = VariableDraft()
                aws.key = "AWS"
                aws.multi = true
                aws.scope = .product(current.id)
                aws.fields = [SecretFieldDraft(key: "AWS_ACCESS_KEY_ID", value: "aws-id-selftest-value"),
                              SecretFieldDraft(key: "AWS_SECRET_ACCESS_KEY", value: "aws-key-selftest-value")]
                check("a secret with several fields saves one Keychain item per field",
                      model.saveSecretFields(aws) == nil
                      && model.portfolio.variables.filter { $0.group == "AWS" }.map(\.key).sorted() == ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"]
                      && model.portfolio.variables.filter { $0.group == "AWS" }.allSatisfy { $0.credential.map { model.keychain.exists($0.locator) } == true })
                var plain = VariableDefinition()
                plain.key = "LOG_LEVEL_SELFTEST"
                plain.plainValue = "debug-selftest-value"
                plain.scope = .product(current.id)
                model.portfolio.variables.append(plain)
                let moved = model.moveValuesToKeychain()
                let movedVariable = model.portfolio.variables.first { $0.key == "LOG_LEVEL_SELFTEST" }
                check("a plain value moves to the Keychain", moved == 1 && movedVariable?.isSecret == true && movedVariable?.plainValue == nil
                      && movedVariable?.credential.flatMap { try? model.keychain.read($0.locator) } == "debug-selftest-value")
                let put = CredentialReference.keychain()
                try? model.keychain.write("agent-put-selftest-value", locator: put.locator)
                @MainActor func define(replace: Bool) -> IPCResponse {
                    model.dispatchIPC(IPCRequest(method: "secret.define", params: [
                        "product": .string(current.slug), "name": .string("STRIPE_SELFTEST"), "env": .string("development"), "replace": .bool(replace),
                        "fields": .array([.object(["key": .string("STRIPE_SELFTEST"), "locator": .string(put.locator)])]),
                    ]))
                }
                let stored = define(replace: false)
                check("an agent's secret put adds the secret from its Keychain item", stored.ok
                      && model.portfolio.variables.contains { $0.key == "STRIPE_SELFTEST" && $0.credential?.locator == put.locator }, stored.error ?? "")
                check("storing the same name again needs --replace", define(replace: false).ok == false && define(replace: true).ok)
                let unknown = model.dispatchIPC(IPCRequest(method: "secret.define", params: [
                    "product": .string(current.slug), "name": .string("GHOST"),
                    "fields": .array([.object(["key": .string("GHOST"), "locator": .string(UUID().uuidString)])]),
                ]))
                check("a secret with no Keychain item is refused", !unknown.ok && !model.portfolio.variables.contains { $0.key == "GHOST" })
                var vercel = VariableDraft()
                vercel.key = "VERCEL_TOKEN_SELFTEST"
                vercel.value = "vercel-selftest-value"
                vercel.scope = .global
                vercel.sharedWith = [current.id]
                let others = model.products.filter { $0.id != current.id && !$0.isDemo }
                check("a shared token reaches only the products chosen", model.saveVariable(vercel) == nil
                      && model.resolved(for: model.product(current.id)!, tier: .development).contains { $0.key == "VERCEL_TOKEN_SELFTEST" && $0.state.delivers }
                      && others.allSatisfy { other in !model.resolved(for: other, tier: .development).contains { $0.key == "VERCEL_TOKEN_SELFTEST" } })
                model.saveNow()
                let vault = [model.store.location.portfolioURL, model.store.location.auditURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
                check("no stored value is in the saved files or the audit log", !vault.contains("selftest-value"))
                let export = (try? PortfolioExporter.export(model.portfolio)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                check("the export holds no secret value", !export.contains("selftest-value") && export.contains("API_TOKEN"))
                // One secret shared by Production and development, split into its own Production copy.
                var shared = VariableDraft()
                shared.key = "SHARED_SELFTEST_KEY"
                shared.value = "shared-selftest-value"
                shared.scope = .product(current.id)
                shared.allowedTiers = [.development, .production]
                check("a secret shared with Production saves and is listed to fix", model.saveVariable(shared) == nil
                      && VariableResolver.sharedWithProduction(model.portfolio.variables).contains { $0.key == "SHARED_SELFTEST_KEY" })
                if let original = model.portfolio.variables.first(where: { $0.key == "SHARED_SELFTEST_KEY" }) {
                    await model.splitSecrets([original])
                    let halves = model.portfolio.variables.filter { $0.key == "SHARED_SELFTEST_KEY" }
                    let copy = halves.first { $0.allowedTiers == [.production] }
                    var copied: String?
                    if let reference = copy?.credential { copied = try? await model.credentials.value(for: reference) }
                    check("splitting gives Production its own Keychain item with the same value", halves.count == 2
                          && halves.contains { $0.id == original.id && $0.allowedTiers == [.development] }
                          && copy?.credential?.locator != original.credential?.locator && copied == "shared-selftest-value")
                    check("the split pair is not a duplicate and not shared any more", VariableResolver.warnings(model.portfolio.variables).allSatisfy { !$0.contains("SHARED_SELFTEST_KEY") })
                    let saved = (try? String(contentsOf: model.store.location.portfolioURL, encoding: .utf8)) ?? ""
                    check("the split value is in no saved file", !saved.contains("shared-selftest-value"))
                    for half in halves { model.deleteVariable(half) }
                }
                if Runtime.usesRealKeychain { await keychainPass(model: model, productID: product.id) }
            }
            await terminalChecks(model: model)
            skillChecks(model: model)
            await mcpChecks(model: model)
            await runSetupPlayChecks(model: model)
            await planEditingChecks(model: model)
            essentialsChecks(model: model)
            localSiteChecks(model: model)
            appChecks(model: model)
            await keysFileChecks(model: model)
            await cloneChecks(model: model)
            check("the palette never lists a secret", !model.paletteCommands {}.contains { $0.label.contains("selftest-value") })
            model.removeDemo()
            check("removing the demo leaves real products", !model.hasDemo && model.products.count == 3)
            await genesisChecks(model: model)
            await issueReportChecks(model: model)
            await memoryChecks(model: model)
            await agentChoiceChecks(model: model)
            await remoteMacChecks(model: model)
            await groupAgentChecks(model: model)
            await siteForgeChecks(model: model)
            // Reviews start another agent; the self-test starts none (a test run skips them anyway).
            model.overseerSettings.reviewTasks = false
            await planChecks(model: model)
            await overseerChecks(model: model)

            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
    }

    /// Walkthrough 7 with the real Keychain and the real CLI: this binary, started as
    /// `forgedeck exec`, gives a child process the development token and refuses the production one.
    private static func keychainPass(model: AppModel, productID: UUID) async {
        guard let binary = Bundle.main.executableURL, let product = model.product(productID),
              let development = product.environment(tier: .development) else { return }
        var profile = TerminalProfile()
        profile.name = "tests"
        profile.environmentID = development.id
        profile.checkoutID = product.primaryCheckout?.id
        profile.allowedExecutables = ["awk"]
        profile.variableAllowlist = ["API_TOKEN"]
        var greedy = profile
        greedy.id = UUID()
        greedy.name = "greedy"
        greedy.variableAllowlist = ["API_TOKEN", "PROD_ONLY"]
        model.update(productID) { $0.profiles = [profile, greedy] }
        var prodOnly = VariableDraft()
        prodOnly.key = "PROD_ONLY"
        prodOnly.value = "prodonly-selftest-value"
        prodOnly.scope = .product(productID)
        prodOnly.allowedTiers = [.production]
        check("a production-only secret saves to the Keychain", model.saveVariable(prodOnly) == nil)
        model.saveNow()
        let stored = model.portfolio.variables.compactMap(\.credential).allSatisfy { model.keychain.exists($0.locator) }
        check("each secret is a Keychain item", stored)

        let slug = product.slug
        let home = model.store.location.directory.path
        func cli(_ arguments: [String]) async -> ProcessResult? {
            var environment = ProcessInfo.processInfo.environment
            environment["FORGEDECK_HOME"] = home
            return try? await SystemProcessRunner().run(ProcessRequest(executable: binary, arguments: arguments, environment: environment, timeout: 30))
        }
        // awk prints the length of what it received: proof of delivery without printing the value.
        let program = ["awk", "BEGIN { print length(ENVIRON[\"API_TOKEN\"]) \":\" length(ENVIRON[\"PROD_ONLY\"]) }"]
        let granted = await cli(["exec", "--product", slug, "--environment", "development", "--profile", "tests", "--"] + program)
        check("forgedeck exec gives the child the development token", granted?.stdout.contains("\("dev-selftest-value".count):0") == true,
              "exit \(granted?.exitCode ?? -1) out=\(granted?.stdout ?? "") err=\(granted?.stderr ?? "")")
        check("exec names what it granted, not the value", granted?.stderr.contains("API_TOKEN") == true && granted?.stderr.contains("selftest-value") == false)
        let forged = await cli(["exec", "--product", slug, "--environment", "production", "--profile", "tests", "--"] + program)
        check("a development profile cannot be pointed at production", forged?.exitCode == CLIExit.denied, "exit \(forged?.exitCode ?? -1)")
        let blocked = await cli(["exec", "--product", slug, "--environment", "development", "--profile", "greedy", "--"] + program)
        check("a production secret is denied in development", blocked?.exitCode == CLIExit.denied && blocked?.stderr.contains("PROD_ONLY") == true,
              "exit \(blocked?.exitCode ?? -1) err=\(blocked?.stderr ?? "")")
        let shell = await cli(["exec", "--product", slug, "--environment", "development", "--profile", "tests", "--", "sh", "-c", "env"])
        check("a program the profile does not list is denied", shell?.exitCode == CLIExit.denied)
        let printed = await cli(["env", "list", slug, "--environment", "development", "--json"])
        check("env list shows names without values", printed?.stdout.contains("API_TOKEN") == true && printed?.stdout.contains("selftest-value") == false)
        let audit = (try? String(contentsOf: model.store.location.auditURL, encoding: .utf8)) ?? ""
        check("the audit log records the grant and the denials", audit.contains("exec.granted") && audit.contains("exec.denied"))
        check("the audit log holds no secret value", !audit.contains("selftest-value"))
        let saved = [model.store.location.portfolioURL, model.store.location.cacheURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        check("the saved files hold no secret value", !saved.contains("selftest-value"))

        // Rotation replaces the Keychain item in place, and the next run sees the new value.
        if let variable = model.portfolio.variables.first(where: { $0.key == "API_TOKEN" && $0.allowedTiers == [.development] }) {
            var rotate = VariableDraft()
            rotate.existingID = variable.id
            rotate.key = variable.key
            rotate.scope = variable.scope
            rotate.allowedTiers = [.development]
            rotate.value = "rotated-selftest-value-longer"
            check("rotating a secret saves", model.saveVariable(rotate) == nil)
            model.saveNow()
            let after = await cli(["exec", "--product", slug, "--environment", "development", "--profile", "tests", "--"] + program)
            check("the next run receives the rotated value", after?.stdout.contains("\("rotated-selftest-value-longer".count):0") == true, after?.stdout ?? "")
        }
        for variable in model.portfolio.variables { model.deleteVariable(variable) }
        let leftovers = model.portfolio.variables.isEmpty
        check("deleting the variables removes their Keychain items", leftovers)
    }

    /// The in-app terminal: a real PTY, the folder with an apostrophe, the running indicator, the exit code.
    /// Adding skills from a fetched repository, into a temporary home folder (never the real ~/.claude).
    private static func skillChecks(model: AppModel) {
        let fm = FileManager.default
        let base = model.store.location.directory.appending(path: "skills-test")
        let home = base.appending(path: "home"), clone = fm.temporaryDirectory.appending(path: "ForgeDeck-skills-selftest-\(UUID().uuidString)/repo")
        do {
            for (path, name) in [(".claude/skills/demo-skill", "demo-skill"), ("skills/demo-skill", "demo-skill"), ("skills/other", "other")] {
                let folder = clone.appending(path: path)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try "---\nname: \(name)\ndescription: Self-test skill \(path).\n---\n".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
            }
            try fm.createDirectory(at: home.appending(path: ".claude/skills/other"), withIntermediateDirectories: true)
            try "mine".write(to: home.appending(path: ".claude/skills/other/SKILL.md"), atomically: true, encoding: .utf8)
        } catch {
            return check("a skill repository can be laid out", false, error.localizedDescription)
        }
        model.agentHome = home
        // A second copy of the clone, for the per-project install (installing deletes the clone it used).
        let projectClone = fm.temporaryDirectory.appending(path: "ForgeDeck-skills-selftest-\(UUID().uuidString)/repo")
        try? fm.createDirectory(at: projectClone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: clone, to: projectClone)
        let found = AgentSkills.discover(in: clone)
        check("skills are found in a repository, one entry per skill", found.map(\.name) == ["demo-skill", "other"], found.map(\.name).joined(separator: ","))
        model.installSkills(SkillPlan(repository: "example/skills", commit: "0123456789abcdef", folder: clone, skills: found), names: ["demo-skill", "other"], targets: [.claude])
        let added = home.appending(path: ".claude/skills/demo-skill/SKILL.md")
        check("an added skill is copied from the Claude Code copy", (try? String(contentsOf: added, encoding: .utf8))?.contains(".claude/skills/demo-skill") == true)
        check("a skill added some other way is kept", (try? String(contentsOf: home.appending(path: ".claude/skills/other/SKILL.md"), encoding: .utf8)) == "mine")
        check("the toast says what happened", model.toast?.text.contains("Kept your own other") == true, model.toast?.text ?? "")
        check("the clone is deleted after adding", !fm.fileExists(atPath: clone.path))
        check("the Toolbox lists the added skill", AgentSkills.installed(home: home).map(\.name) == ["demo-skill"])
        // A product's skill goes into the product's folder, so only sessions in that project load it.
        let project = base.appending(path: "project")
        model.installSkills(SkillPlan(repository: "example/skills", commit: "0123456789abcdef", folder: projectClone, skills: AgentSkills.discover(in: projectClone),
                                      projectFolder: project, projectName: "Selftest"), names: ["other"], targets: [.claude])
        check("a skill added for a product goes into its own .claude/skills", fm.fileExists(atPath: project.appending(path: ".claude/skills/other/SKILL.md").path))
        check("a skill added for a product is not added for every project", AgentSkills.installed(home: home).map(\.name) == ["demo-skill"])
        check("the toast names the product's folder", model.toast?.text.contains("Selftest/.claude/skills") == true, model.toast?.text ?? "")
        check("plugins are installed for the product only", SkillSuggestions.installArguments(plugin: "p", marketplace: "m").suffix(2) == ["--scope", "project"])
        check("MCP servers are only added for one project where the agent has per-project lists", !MCPEditor.scopes("claude").contains(.everyProject) && MCPEditor.scopes("codex").isEmpty)
        model.agentHome = nil
        try? fm.removeItem(at: base)
    }

    /// Add Product › GitHub Repository with "Clone to this Mac": the repository becomes a product and its clone that
    /// product's local folder. git rewrites the GitHub URL to a local bare repository, so nothing reaches the network.
    private static func cloneChecks(model: AppModel) async {
        let fm = FileManager.default
        let base = model.store.location.directory.appending(path: "clone-test")
        let origin = base.appending(path: "origin/selftest-clone.git"), work = base.appending(path: "work"), parent = base.appending(path: "Projects")
        guard let git = ExecutableLocator.find("git") else { return check("git is installed for the clone check", false) }
        let runner = SystemProcessRunner()
        func run(_ arguments: [String], in folder: URL) async -> Bool {
            (try? await runner.run(ProcessRequest(executable: git, arguments: arguments, workingDirectory: folder, timeout: 30)))?.ok == true
        }
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true); try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { return check("a repository to clone can be made", false, error.localizedDescription) }
        try? "# Self-test\n".write(to: work.appending(path: "README.md"), atomically: true, encoding: .utf8)
        var made = true
        for (arguments, folder) in [(["init", "-q"], work), (["add", "README.md"], work),
                                    (["-c", "user.name=Self Test", "-c", "user.email=selftest@example.invalid", "commit", "-q", "-m", "First"], work),
                                    (["clone", "-q", "--bare", work.path, origin.path], base)] where made {
            made = await run(arguments, in: folder)
        }
        guard made else { try? fm.removeItem(at: base); return check("a repository to clone can be made", false) }
        // git reads config from the environment; the clone's own process inherits it.
        let keys = ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "url.\(base.appending(path: "origin").path)/.insteadOf",
                    "GIT_CONFIG_VALUE_0": "git@github.com:selftest/"]
        for (key, value) in keys { setenv(key, value, 1) }
        defer { for key in keys.keys { unsetenv(key) } }

        guard let url = RepositoryURL.parse("git@github.com:selftest/selftest-clone.git") else { return check("the repository URL parses", false) }
        let product = model.addRepository(url, original: "git@github.com:selftest/selftest-clone.git", group: "Self-test")
        guard let repository = model.product(product.id)?.repositories.first else { return check("the repository is added as a product", false) }
        await model.cloneRepository(repository, into: parent, for: product.id)
        let destination = parent.appending(path: "selftest-clone")
        check("Add and Clone clones into the chosen folder", fm.fileExists(atPath: destination.appending(path: "README.md").path), model.toast?.text ?? "")
        let checkout = model.product(product.id)?.checkouts.first
        check("the clone becomes the product's local folder",
              checkout.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path } == true, checkout?.path ?? "none")
        await model.cloneRepository(repository, into: parent, for: product.id)
        check("a second clone never overwrites the folder", model.toast?.isError == true && model.product(product.id)?.checkouts.count == 1, model.toast?.text ?? "")

        // Changing the repository (xyz/repo to abc/repo) keeps the entry and moves the folder's origin with it.
        let problem = await model.changeRepository(repository.id, of: product.id, to: "selftest-moved/selftest-clone", updateOrigins: true)
        let moved = model.product(product.id)?.repositories.first
        check("a repository can be pointed at another owner", problem == nil && moved?.id == repository.id && moved?.fullName == "selftest-moved/selftest-clone",
              problem ?? moved?.fullName ?? "none")
        let originNow = await GitService().origin(path: destination.path)
        check("the local folder's origin follows the new repository", originNow == "git@github.com:selftest-moved/selftest-clone.git", originNow ?? "none")
        let same = await model.changeRepository(repository.id, of: product.id, to: "selftest-moved/selftest-clone", updateOrigins: true)
        check("pointing a repository where it already points is refused", same != nil)
        if let current = model.product(product.id) { model.portfolio.products.removeAll { $0.id == current.id }; model.save() }
        try? fm.removeItem(at: base)
    }

    /// MCP servers from a temporary home folder and checkout: configs matched to a product, tools read from its code.
    private static func mcpChecks(model: AppModel) async {
        let fm = FileManager.default
        let base = model.store.location.directory.appending(path: "mcp-test")
        let home = base.appending(path: "home"), checkout = base.appending(path: "code/acme-cme")
        do {
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            try fm.createDirectory(at: checkout.appending(path: "includes/Mcp"), withIntermediateDirectories: true)
            let config = #"{"mcpServers":{"acme-cme-prod":{"type":"http","url":"https://acme.example/wp-json/acme-cme/mcp","headers":{"Authorization":"Basic c2VjcmV0"}}},"projects":{"\#(checkout.path)":{"mcpServers":{"acme-cme":{"type":"http","url":"http://localhost:10003/wp-json/acme-cme/mcp"}}}}}"#
            try config.write(to: home.appending(path: ".claude.json"), atomically: true, encoding: .utf8)
            try "<?php\nreturn array(\n 'get-thing' => array(\n  'label' => 'Get a thing',\n  'description' => 'Reads one thing.',\n  'readonly' => true,\n  'run' => 'x',\n ),\n 'save-thing' => array(\n  'label' => 'Save a thing',\n  'description' => 'Saves it.',\n  'run' => 'y',\n ),\n);\n"
                .write(to: checkout.appending(path: "includes/Mcp/Abilities.php"), atomically: true, encoding: .utf8)
        } catch {
            return check("an MCP setup can be laid out", false, error.localizedDescription)
        }
        var product = Product()
        product.slug = "acme-cme"
        product.name = "Acme CME"
        var local = LocalCheckout()
        local.path = checkout.path
        product.checkouts = [local]
        model.agentHome = home
        let before = model.mcpVersion
        model.refreshMCP(only: product)
        for _ in 0..<50 where model.mcpVersion == before { try? await Task.sleep(for: .milliseconds(100)) }
        let info = model.mcpInfo(product)
        check("MCP servers are matched to the product from its configs", Set(info.serverNames) == ["acme-cme", "acme-cme-prod"], info.serverNames.joined(separator: ","))
        check("a production MCP server is flagged", info.reachesProduction)
        check("MCP tools are read from the code, with reads and writes told apart", info.primaryCode?.readOnlyCount == 1 && info.primaryCode?.writeCount == 1)
        check("no MCP credential or URL path reaches the context file",
              MCPInventory.contextSection(info).map { !$0.contains("c2VjcmV0") && !$0.contains("wp-json") && $0.contains("acme-cme-prod") } == true)

        // Antigravity keeps one list in ~/.gemini/config. The tab shows it and suggests servers for a web product.
        do {
            try fm.createDirectory(at: home.appending(path: ".gemini/config"), withIntermediateDirectories: true)
            try #"{"mcpServers":{"pw":{"command":"npx","args":["-y","@playwright/mcp@latest"]},"docs":{"serverUrl":"https://docs.example/mcp"}}}"#
                .write(to: home.appending(path: ".gemini/config/mcp_config.json"), atomically: true, encoding: .utf8)
            try #"{"dependencies":{"react":"19.0.0","@supabase/supabase-js":"2.0.0"}}"#.write(to: checkout.appending(path: "package.json"), atomically: true, encoding: .utf8)
        } catch {
            check("an Antigravity MCP config can be laid out", false, error.localizedDescription)
        }
        product.agentProgram = "agy"
        let again = model.mcpVersion
        model.refreshMCP(only: product)
        for _ in 0..<50 where model.mcpVersion == again { try? await Task.sleep(for: .milliseconds(100)) }
        let agy = model.mcpSessionServers(product)
        check("Antigravity's MCP servers show on the MCP tab, loaded in every project",
              Set(agy.map(\.entry.name)) == ["pw", "docs"] && agy.allSatisfy { $0.scope == .everyProject }, agy.map(\.entry.name).joined(separator: ","))
        let suggested = model.mcpSuggestions(product).map(\.name)
        check("the MCP tab suggests servers for what is in the folder, leaving out one already loaded and sign-in ones agy may not handle",
              suggested.contains("chrome-devtools") && suggested.contains("context7") && !suggested.contains("playwright") && !suggested.contains("supabase"),
              suggested.joined(separator: ","))
        check("Antigravity adds a server with its own command", (try? MCPEditor.addArguments(program: "agy", name: "context7", kind: .command,
              target: "npx -y @upstash/context7-mcp", scope: .everyProject)) == ["mcp", "add", "context7", "--", "npx", "-y", "@upstash/context7-mcp"])
        model.mcpSuggestionCache.removeAll()
        model.agentHome = nil
        model.mcpEntries = []
        model.mcpCode = [:]
        model.mcpCache.removeAll()
        try? fm.removeItem(at: base)
    }

    private static func terminalChecks(model: AppModel) async {
        let folder = model.store.location.directory.appending(path: "it's a repo dir").path
        guard let echo = TerminalLaunch.command(["/bin/echo", "forgedeck-pty-ok"], kind: .command, title: "echo", in: folder) else {
            return check("a command runs in the in-app terminal", false, "launch could not be built")
        }
        let first = model.terminals.open(echo, productID: nil, checkoutID: nil)
        check("a command runs in the in-app terminal and its output is on screen", await wait(5) { first.text.contains("forgedeck-pty-ok") }, first.text)
        check("the session records the exit code", await wait(5) { first.state == .exited(0) }, "\(first.state)")
        first.refreshForeground()
        check("a terminal records when it last printed", first.lastOutputAt != nil)
        model.saveTerminalLogs(.now)
        AppModel.logQueue.sync {}  // Logs are written off the main thread.
        let saved = TerminalLog.find(String(first.id.uuidString.prefix(8)), location: model.store.location)
        check("a terminal's output is saved where the command line reads it without the app",
              saved.map { TerminalLog.read($0, lines: 20, location: model.store.location).lines.contains("forgedeck-pty-ok") } == true
              && saved?.isRunning == false, saved.map { "\($0)" } ?? "no log")

        // The memory guard measures a terminal's whole process tree and never picks its shell to stop.
        let own = MemoryGuard.usage(tree: getpid())
        check("the memory guard measures a process tree", own.first.map { $0.bytes > 0 } == true, "\(own.prefix(3))")
        check("the memory guard never stops a terminal's own shell", MemoryGuard.victim(own, root: getpid())?.pid != getpid())

        // A plain shell without the user's startup files, so the check does not depend on them.
        var shell = TerminalLaunch.shell(in: folder, title: "shell")
        shell.executable = "/bin/zsh"
        shell.arguments = ["-f"]
        shell.execName = nil
        let second = model.terminals.open(shell, productID: nil, checkoutID: nil)
        try? await Task.sleep(for: .milliseconds(400))
        second.send("pwd\r")
        check("a shell opens in a folder whose name has an apostrophe", await wait(5) { second.text.contains("it's a repo dir") }, second.text)
        check("an idle shell shows no foreground program", second.foreground == nil && !second.isBusy)

        // A file dropped on the terminal types its escaped path; the shell reads it as one word.
        let board = NSPasteboard(name: NSPasteboard.Name("ForgeDeck.selftest.drop"))
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: folder) as NSURL])
        let dropped = DropTerminalView.text(from: board, saving: true) ?? ""
        board.releaseGlobally()
        second.send("ls -d ")
        second.view.pasteText(dropped)
        _ = await wait(5) { second.text.contains("repo\\ dir") }
        second.send("&& echo drop-$((40+2))-ok\r")
        check("a dropped folder types a path the shell reads", await wait(5) { second.text.contains("drop-42-ok") }, dropped + "\n" + second.text)
        second.send("sleep 20\r")
        check("the indicator names the running program", await wait(5) { second.refreshForeground(); return second.foreground == "sleep" }, second.foreground ?? "nil")
        check("a busy session counts as running", second.isBusy && model.terminals.running.contains { $0.id == second.id })
        model.terminals.close(second)
        check("closing a session ends its processes", await wait(5) { !second.isRunning }, "\(second.state)")
        // The dock follows the product the window shows.
        let productA = UUID(), productB = UUID()
        let host = model.terminals
        host.scope = nil
        let otherShell = host.open(echo, productID: productB, checkoutID: nil)
        host.scope = productA
        check("on a product page another product's terminal is hidden", !host.visible.contains { $0.id == otherShell.id } && host.hiddenCount == 1)
        check("a shell with no product shows on every page", host.visible.contains { $0.id == first.id })
        let ownShell = host.open(echo, productID: productA, checkoutID: nil)
        check("the dock shows this product's terminal", host.selected?.id == ownShell.id)
        host.showAll = true
        host.select(otherShell)
        check("All Terminals shows every product's sessions", host.visible.count == host.sessions.count)
        host.scope = productB
        check("changing page goes back to following the product", host.isScoped && host.selected?.id == otherShell.id)
        host.scope = productA
        check("coming back to a product shows its own terminal", host.selected?.id == ownShell.id)
        // A plan continuing in another product opens its terminal quietly: this page's dock stays on this product.
        let background = host.quietly { host.open(echo, productID: productB, checkoutID: nil) }
        host.quietly { host.select(background) }
        check("a plan continuing in another product does not take over this product's dock",
              host.isScoped && host.selected?.id == ownShell.id && !host.visible.contains { $0.id == background.id } && host.hiddenCount == 2,
              "scoped=\(host.isScoped) hidden=\(host.hiddenCount)")
        let backgroundHere = host.quietly { host.open(echo, productID: productA, checkoutID: nil) }
        check("a plan continuing in this product shows its new terminal", host.isScoped && host.selected?.id == backgroundHere.id)
        host.close(background)
        host.close(backgroundHere)
        host.close(otherShell)
        host.close(ownShell)
        host.scope = nil

        model.terminals.close(first)
        check("closing the last session hides the dock", !model.terminals.isVisible && model.terminals.sessions.isEmpty)
    }

    /// New Project in a temporary folder: the folder, Git, and product; refusals; a real generator in a terminal;
    /// and a blueprint approved without starting an agent.
    /// A plan: the agent's file becomes a checklist, executing sends the ticked steps, left-out steps become issues,
    /// and reported steps finish the plan and the issue it came from.
    /// Set Up Run wrote run.json and nothing is saved yet: Play opens the review instead of a guessed command, and saving runs it.
    private static func runSetupPlayChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-runsetup-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "selftest-run")
        let request = GenesisRequest(name: "Selftest Run", idea: "", parent: root.path, folder: "selftest-run", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil,
              let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
            return check("a product for the run setup checks", false)
        }
        let file = folder.appending(path: RunSetup.relativePath)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(#"{"commands":[{"label":"Selftest Launch","kind":"desktop","steps":[["true"]],"terminal":false}]}"#.utf8).write(to: file)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        model.play(model.product(product.id) ?? product)
        var opened = false
        if case .runSetup(let id) = model.sheet { opened = id == product.id }
        check("Play opens the run setup review when the agent's command is not saved yet", opened && model.pendingRunSetupPlay == product.id)
        model.sheet = nil
        model.addRunCommands(model.runProposals(model.product(product.id) ?? product), to: model.product(product.id) ?? product)
        let saved = model.product(product.id)?.recipes.first { $0.label == "Selftest Launch" }
        // A command that does not keep a terminal shows its run log: that it opened is the sign it ran.
        var ran = false
        if case .runLog = model.sheet { ran = true }
        check("saving from Play's review approves the command, runs it, and Play runs it from then on",
              saved?.isApproved == true && model.pendingRunSetupPlay == nil && ran
              && model.playOptions(model.product(product.id) ?? product).first?.recipeID == saved?.id,
              "approved=\(saved?.isApproved == true) pending=\(model.pendingRunSetupPlay != nil) sheet=\(String(describing: model.sheet))")
        _ = await wait(10) { model.runLogs.allSatisfy { $0.task == nil || $0.exitCode != nil } }
        model.sheet = nil
        model.remove(model.product(product.id) ?? product)
    }

    /// The first-run card's tools: what is missing is what the palette and the button offer to install.
    /// An installed app's MCP server shows up in the MCP tab of a product it fits, and only once it is installed.
    private static func appChecks(model: AppModel) {
        let folder = model.store.location.directory.appending(path: "selftest-godot-game")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("[gd_resource]".utf8).write(to: folder.appending(path: "project.godot"))
        var product = Product(name: "Godot selftest")
        var checkout = LocalCheckout()
        checkout.path = folder.path
        product.checkouts = [checkout]
        model.installedAppsPreview = []
        check("no Godot server while Godot is not installed", !model.mcpSuggestions(product).contains { $0.name == "godot" })
        check("the palette offers to install a missing app", model.paletteCommands {}.contains { $0.id == "app-godot" })
        model.installedAppsPreview = ["godot", "firefox"]
        let names = model.mcpSuggestions(product).map(\.name)
        check("an installed Godot adds its MCP server to a Godot game's MCP tab, and Firefox's does not", names.contains("godot") && !names.contains("firefox-devtools"),
              names.joined(separator: ", "))
        model.installedAppsPreview = nil
        model.mcpSuggestionCache[product.id] = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// A keys file carries a Keychain secret to another install: sealed, readable only by its owner, and back in the
    /// Keychain after import.
    private static func keysFileChecks(model: AppModel) async {
        var draft = VariableDraft()
        draft.key = "KEYS_SELFTEST_TOKEN"
        draft.value = "keys-selftest-value-8c1f"
        draft.allowedTiers = [.development]
        check("a secret to move saves", model.saveVariable(draft) == nil)
        guard let variable = model.portfolio.variables.first(where: { $0.key == draft.key }), let locator = variable.credential?.locator else { return }
        let url = model.store.location.directory.appending(path: "selftest.\(KeyBundle.fileExtension)")
        let passphrase = "harbor velvet quartz ninety"
        let exported = await model.exportKeys(passphrase: passphrase, to: url)
        let data = (try? Data(contentsOf: url)) ?? Data()
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
        check("Export Keys writes a sealed file only its owner can read", exported == nil && !data.isEmpty && mode == 0o600
              && !String(decoding: data, as: UTF8.self).contains(draft.value) && !String(decoding: data, as: UTF8.self).contains(draft.key),
              exported ?? "mode \(String(mode, radix: 8))")
        try? model.keychain.delete(locator)
        check("a wrong passphrase imports nothing", model.importKeys(url, passphrase: passphrase + "!", replace: false) != nil && !model.keychain.exists(locator))
        check("Import Keys puts the value back in the Keychain", model.importKeys(url, passphrase: passphrase, replace: false) == nil
              && (try? model.keychain.read(locator)) == draft.value)
        try? model.keychain.delete(locator)
        model.portfolio.variables.removeAll { $0.id == variable.id }
        try? FileManager.default.removeItem(at: url)
    }

    /// A plugin linked into a Local site: Play opens that site, and a site made in Local shows up without a restart.
    private static func localSiteChecks(model: AppModel) {
        var product = Product(name: "WP selftest")
        var checkout = LocalCheckout()
        checkout.path = "/Users/me/code/wp-selftest"
        product.checkouts = [checkout]
        var link = InstallLink()
        link.checkoutID = checkout.id
        link.destinationFolder = "/Users/me/Local Sites/fresh/app/public/wp-content/plugins"
        link.linkName = "wp-selftest"
        link.kind = .wordpressPlugin
        product.installLinks = [link]
        model.localSitesPreview = []
        check("with no Local site, Play has no site to open", model.playOptions(product).isEmpty)
        model.localSitesPreview = [LocalSite(id: "f1", name: "Fresh", path: "/Users/me/Local Sites/fresh", domain: "fresh.local", status: "halted")]
        let url = model.playOptions(product).first?.url
        check("a site made in Local shows up for Play without a restart", url == "http://fresh.local/wp-admin/", url ?? "none")
        check("Play knows that site is stopped", url.flatMap { LocalSite.site(serving: $0, in: model.localSites) }?.isStopped == true)
        model.localSitesPreview = nil
    }

    private static func essentialsChecks(model: AppModel) {
        let missing = Toolbox.missingEssentials()
        let commands = model.paletteCommands(openSettings: {})
        check("the agent essentials are offered when one is missing, and not when all are installed",
              commands.contains { $0.id == "essentials" } == !missing.isEmpty
              && Toolbox.essentials.allSatisfy { spec in Toolbox.catalog.contains { $0.id == spec.id } },
              "missing=\(missing.map(\.id).joined(separator: ","))")
        model.essentialsMissingPreview = ["ffmpeg"]
        model.essentialsDismissed = false
        let offered = !model.missingEssentials.isEmpty
        model.essentialsDismissed = true
        check("an existing portfolio is offered the missing essentials until the card is closed",
              offered && model.missingEssentials.map(\.id) == ["ffmpeg"] && model.essentialsDismissed
              && !UserDefaults.standard.bool(forKey: "essentials.dismissed"), "a test run never saves the choice")
        model.essentialsDismissed = false
        model.essentialsMissingPreview = nil
        let hints = Toolbox.agentHints()
        check("installed essentials are named in the agent's context", Toolbox.essentials.filter { $0.agentHint != nil && Toolbox.status($0).isUsable }
              .allSatisfy { spec in hints.contains(spec.agentHint!) })
    }

    /// A plan is edited at any point: the person rewrites a step, a running task's agent adds and changes later tasks
    /// through its checkpoint (once, and never a step the person wrote), and an audit starts a plan of its own.
    private static func planEditingChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-planedit-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "selftest-planedit")
        let request = GenesisRequest(name: "Selftest Plan Edit", idea: "", parent: root.path, folder: "selftest-planedit", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil,
              let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }),
              let plan = model.beginPlan("dark mode", issue: nil, in: product) else {
            return check("a product for the plan editing checks", false)
        }
        // Add Product from away: a folder becomes a product once, with the name and group asked for.
        let away = root.appending(path: "selftest-add-away")
        try? FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        let addAway = IPCRequest(method: FolderImport.ipcMethod, params: ["path": .string(away.path), "name": .string("Selftest Added Away"), "group": .string("Selftest")])
        let before = model.products.count
        let added = model.dispatchIPC(addAway)
        let addedProduct = added.data?["slug"]?.stringValue.flatMap { model.portfolio.product(slug: $0) }
        check("a folder added from away is a product with its name, slug and group", added.ok && addedProduct?.name == "Selftest Added Away"
              && addedProduct?.slug == "selftest-added-away" && addedProduct?.group == "Selftest" && addedProduct?.checkouts.count == 1, added.message ?? added.error ?? "")
        let repeated = model.dispatchIPC(addAway)
        check("adding the same folder again adds nothing", repeated.ok && repeated.data?["result"]?.stringValue == "already_added"
              && model.products.count == before + 1, repeated.message ?? repeated.error ?? "")
        let missing = model.dispatchIPC(IPCRequest(method: FolderImport.ipcMethod, params: ["path": .string(root.path + "/none")]))
        check("a folder that is not there is refused", !missing.ok && model.products.count == before + 1, missing.error ?? "")
        if let addedProduct { model.remove(addedProduct) }

        let planFile = folder.appending(path: FeaturePlans.relativePath)
        try? FileManager.default.createDirectory(at: planFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(#"{"plan": "\#(plan.id.uuidString)", "title": "Dark mode", "steps": [{"id": "1", "title": "Variables"}, {"id": "2", "title": "Palette"}, {"id": "3", "title": "Switcher"}, {"id": "4", "title": "Docs"}]}"#.utf8).write(to: planFile)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        guard let ready = model.plan(plan.id, in: product.id), ready.phase == .ready else { return check("the plan for the editing checks is ready", false) }
        let edited = model.editPlanStep(ready, step: "4", title: "Docs page", detail: "Acceptance: it builds", in: model.product(product.id) ?? product)
        let step = model.plan(plan.id, in: product.id)?.steps.first { $0.id == "4" }
        check("the person edits a step's title and detail", edited && step?.title == "Docs page" && step?.detail == "Acceptance: it builds" && step?.editedByPerson == true)

        // From away (the CLI and MCP go through the same IPC handlers): a step at a chosen place, settings read back,
        // and a plan that names a file the checkout lacks is not started.
        let short = String(plan.id.uuidString.prefix(8))
        let first = model.dispatchIPC(IPCRequest(method: "plan.step.add", params: ["product": .string(product.slug), "plan": .string(short),
                                                                                    "title": .string("Read the brief"), "position": .int(1)]))
        let placed = model.plan(plan.id, in: product.id)?.steps
        check("a step added from away goes where it was asked", first.ok && placed?.first?.title == "Read the brief"
              && first.message?.contains("position 1 of 5") == true, first.message ?? first.error ?? "")
        let nowhere = model.dispatchIPC(IPCRequest(method: "plan.step.add", params: ["product": .string(product.slug), "plan": .string(short),
                                                                                      "title": .string("Lost"), "after": .string("99")]))
        check("a step after one that is not there is refused, not put at the end", !nowhere.ok && model.plan(plan.id, in: product.id)?.steps.count == 5,
              nowhere.error ?? "")
        if let added = placed?.first { model.removePlanStep(model.plan(plan.id, in: product.id)!, step: added.id, in: model.product(product.id) ?? product) }
        let unchanged = model.dispatchIPC(IPCRequest(method: "plan.config", params: ["product": .string(product.slug), "plan": .string(short)]))
        check("plan config with nothing to change says so and shows the settings", unchanged.ok
              && unchanged.message?.hasPrefix("Nothing changed") == true && unchanged.message?.contains("auto-continue off") == true, unchanged.message ?? "")
        let on = model.dispatchIPC(IPCRequest(method: "plan.set_auto_continue", params: ["product": .string(product.slug), "plan": .string(short),
                                                                                       "autoContinue": .bool(true)]))
        check("auto-continue from away is read back after the change", on.ok && on.message?.contains("auto-continue on") == true
              && model.plan(plan.id, in: product.id)?.autoContinue == true, on.message ?? on.error ?? "")
        model.setAutoContinue(model.plan(plan.id, in: product.id)!, false, in: model.product(product.id) ?? product)
        let originalRequest = model.plan(plan.id, in: product.id)!.request
        model.updatePlan(plan.id, in: product.id) { $0.request = "Build it from the brief in docs/SELFTEST-BRIEF.md" }
        let refused = model.dispatchIPC(IPCRequest(method: "plan.start", params: ["product": .string(product.slug), "plan": .string(short)]))
        check("a plan that names a missing file is not started", !refused.ok && refused.error?.contains("docs/SELFTEST-BRIEF.md") == true
              && model.plan(plan.id, in: product.id)?.phase == .ready, refused.error ?? "started")
        model.updatePlan(plan.id, in: product.id) { $0.request = originalRequest }
        check("a plan ready to review is listed for the banner, and Review Plan opens it on the Work tab",
              model.plansToReview.contains { $0.plan.id == plan.id } && {
                  model.reviewPlan(model.plan(plan.id, in: product.id)!, in: model.product(product.id) ?? product)
                  defer { model.sheet = nil }
                  if case .plan(_, let shown) = model.sheet { return shown == plan.id && model.productTab == .plans }
                  return false
              }())
        let prompt = FeaturePlans.planPrompt(model.plan(plan.id, in: product.id)!, issue: nil, product: model.product(product.id) ?? product)
        check("the planning agent is told to point the person at Review Plan", prompt.contains("press Review Plan in the banner"))
        if let item = model.reviews.first(where: { $0.id == "plan-\(plan.id)" }) {
            model.openReview(item)
            let opened: Bool = if case .plan(_, let shown) = model.sheet { shown == plan.id } else { false }
            model.sheet = nil
            check("every review (plans, run setup, environments, blueprint, skills) is in one list that opens its sheet",
                  opened && model.reviewCount(model.product(product.id) ?? product, tab: .plans) == 1)
        } else { check("a ready plan is in the review list", false) }

        model.updatePlan(plan.id, in: product.id) { $0.phase = .executing; $0.steps[0].doneAt = .now }
        let running = model.plan(plan.id, in: product.id)!
        let checkpoint = PlanWorkspace.Checkpoint(plan: plan.id, revision: PlanWorkspace.revision(running), task: "2", run: UUID(), status: .working, summary: "Palette",
                                                  planChanges: PlanChanges(add: [.init(title: "Chart colors")],
                                                                           edit: [.init(task: "3", detail: "Also auto"), .init(task: "4", title: "Agent docs")]))
        let report = PlanWorkspace.Report(checkpoint: checkpoint, written: .now, checkoutPath: folder.path)
        model.applyAgentPlanChanges([report], to: product.id)
        let changed = model.plan(plan.id, in: product.id)
        check("a running task's agent adds a task after it and changes a later one, but not one the person edited",
              changed?.steps.map(\.title) == ["Variables", "Palette", "Chart colors", "Switcher", "Docs page"]
              && changed?.steps[2].addedByTask == "2" && changed?.steps[3].detail == "Also auto" && changed?.steps[3].editedByTask == "2"
              && model.toast?.text.contains("added task") == true,
              changed?.steps.map(\.title).joined(separator: ", ") ?? "none")
        let taskFile = folder.appending(path: PlanWorkspace.path(changed!) + "/tasks/" + PlanWorkspace.taskName(changed!.steps[2]))
        model.applyAgentPlanChanges([report], to: product.id)
        check("the agent's changes apply once, and the new task gets its task file",
              model.plan(plan.id, in: product.id)?.steps.count == 5 && FileManager.default.fileExists(atPath: taskFile.path))

        model.setProductType(.saas, for: model.product(product.id) ?? product)
        let audit = model.beginAuditPlan(.security, focus: "Payments", in: model.product(product.id) ?? product)
        check("a security audit starts a plan of its own that waits for the agent's findings",
              audit?.audit == PlanReviewFocus.security.rawValue && audit?.phase == .planning && audit?.name == "Security audit"
              && audit?.request.contains("Payments") == true && audit?.request.contains("tenant isolation") == true)
        model.remove(model.product(product.id) ?? product)
    }

    private static func planChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-plans-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "selftest-plans")
        let request = GenesisRequest(name: "Selftest Plans", idea: "", parent: root.path, folder: "selftest-plans", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil,
              let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
            return check("a product for the plan checks", false)
        }
        model.addIssue("dark mode", to: product)
        guard let issue = model.product(product.id)?.issues?.first,
              let plan = model.beginPlan("dark mode", issue: issue, in: model.product(product.id) ?? product) else {
            return check("a plan can be requested", false)
        }
        check("a requested plan waits for the agent", model.plan(plan.id, in: product.id)?.phase == .planning)
        let planFile = folder.appending(path: FeaturePlans.relativePath)
        try? FileManager.default.createDirectory(at: planFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{\"plan\": \"\(plan.id.uuidString)\", \"steps\": []}".utf8).write(to: planFile)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let waiting = model.plan(plan.id, in: product.id)
        check("a plan file with a problem is not shown as ready, and says why", waiting?.phase == .planning
              && FeaturePlans.problems(model.planFiles[product.id] ?? [], for: waiting!) == ["It has no steps."])
        let json = """
        {"plan": "\(plan.id.uuidString)", "title": "Dark mode", "summary": "Variables first.",
         "steps": [{"id": "1", "title": "Variables"},
                   {"id": "2", "title": "Palette", "questions": [{"question": "Contrast target?", "prediction": "WCAG AA", "choices": ["WCAG AAA"]}]},
                   {"id": "3", "title": "Switcher", "optional": true}]}
        """
        try? Data(json.utf8).write(to: planFile)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        check("the agent's plan becomes a checklist to review", model.plan(plan.id, in: product.id)?.phase == .ready
              && model.plan(plan.id, in: product.id)?.steps.count == 3 && model.toast?.text.contains("is ready: 3 steps") == true, model.toast?.text ?? "")

        // The experience critic: a new plan is critiqued through its product type's lens; findings wait for the person.
        model.setProductType(.game, for: model.product(product.id) ?? product)
        model.setIconHue(245, for: model.product(product.id) ?? product)
        check("a product's type and icon color are saved", model.product(product.id)?.kind == .game && model.product(product.id)?.hue == 245
              && Monogram.colorName(model.product(product.id)?.hue ?? 0) == "Blue")
        if let ready = model.plan(plan.id, in: product.id) {
            model.startCritique(ready, in: model.product(product.id) ?? product)
            let started = model.plan(plan.id, in: product.id)?.critique
            check("a ready plan's audit starts with the product type's lens", started?.status == .running && started?.kind == .game)
            let critique = """
            {"plan":"\(plan.id.uuidString)","summary":"Good palette work; players never see a preview.","findings":[
             {"severity":"important","action":"edit","step":"2","title":"Step 2: preview the theme","detail":"Players can't tell what they picked.","newTitle":"Palette with a live preview","newDetail":"Show the theme before it is saved."},
             {"severity":"minor","action":"add","after":"1","title":"Remember the last theme","detail":"Returning players lose their choice.","newTitle":"Remember the chosen theme","newDetail":"Saved between launches."},
             {"severity":"minor","action":"remove","step":"9","title":"Drop a step that isn't there","detail":"Ignored."}]}
            """
            try? Data(critique.utf8).write(to: folder.appending(path: PlanCritiques.path(ready)))
            await model.superviseTick()
            let done = model.plan(plan.id, in: product.id)?.critique
            check("the auditor's findings arrive on the plan, unused", done?.status == .done && done?.findings?.count == 2 && done?.open.count == 2
                  && done?.findings?.first?.step == "2" && done?.findings?.map(\.change) == [.edit, .add],
                  done.map { "\($0.status) \($0.findings?.count ?? 0)" } ?? "none")
            let before = model.plan(plan.id, in: product.id)?.steps ?? []
            model.acceptCritique(ready, finding: 1, in: model.product(product.id) ?? product)
            let added = model.plan(plan.id, in: product.id)
            check("an accepted new step goes where the auditor placed it, and counts as used", added?.steps.count == before.count + 1
                  && added?.steps[1].title == "Remember the chosen theme" && added?.steps[1].added == true && added?.critique?.open.count == 1,
                  added?.steps.map(\.title).joined(separator: ", ") ?? "")
            model.acceptCritique(ready, finding: 0, in: model.product(product.id) ?? product)
            let edited = model.plan(plan.id, in: product.id)
            check("an accepted edit changes the step it names", edited?.steps.first { $0.id == "2" }?.title == "Palette with a live preview"
                  && edited?.steps.first { $0.id == "2" }?.detail == "Show the theme before it is saved." && edited?.critique?.open.isEmpty == true)
            // Put the plan back for the checks after this one.
            if var restored = edited {
                restored.steps = before
                model.savePlanEdit(restored, in: model.product(product.id) ?? product, audit: "selftest")
            }
            model.markCritique(ready, finding: 0, in: model.product(product.id) ?? product, audit: "dismiss")
            check("a finding set aside leaves nothing open", model.plan(plan.id, in: product.id)?.critique?.open.isEmpty == true
                  && model.plan(plan.id, in: product.id)?.steps.count == before.count)
            check("automatic plan audits are off unless the person turns them on", !OverseerSettings().critiquePlans)
            if let again = model.plan(plan.id, in: product.id) {
                model.startCritique(again, in: model.product(product.id) ?? product, focuses: [.security, .bestPractices], critic: "claude")
                let picked = model.plan(plan.id, in: product.id)?.critique
                check("Audit Plan runs the audits and the agent the person picked", picked?.status == .running
                      && picked?.focusList == [.security, .bestPractices] && picked?.critic == "claude")
                if let running = model.plan(plan.id, in: product.id) { model.stopCritique(running, in: model.product(product.id) ?? product) }
                let stopped = model.plan(plan.id, in: product.id)?.critique
                check("a running plan audit can be stopped, and says so", stopped?.status == .skipped
                      && stopped?.summary?.hasPrefix("Stopped by you") == true && model.critiqueSession(for: plan.id) == nil)
            }
        }

        let current = model.product(product.id) ?? product
        check("a step's question arrives with the agent's prediction", current.plans?.first { $0.id == plan.id }?.steps[1].questions?.first?.prediction == "WCAG AA")
        let executed = model.recordExecution(plan.id, in: current, skipped: ["3"], notes: ["1": "keep aliases"],
                                             answers: [FeaturePlans.answerKey(step: "2", index: 0): "WCAG AAA"])
        let after = model.product(product.id)
        check("the person's answer replaces the prediction", executed?.steps[1].questions?.first?.outcome == "WCAG AAA")
        if let executed {
            try? PlanWorkspace.save(executed, folder: folder.path)
            let task = try? String(contentsOf: folder.appending(path: PlanWorkspace.path(executed) + "/tasks/task-2.md"), encoding: .utf8)
            check("the task the agent runs on its own gets the decision", task?.contains("The person decided: WCAG AAA") == true)
        }
        check("executing keeps the choices and turns the left-out step into an issue", executed?.phase == .executing
              && executed?.steps.first?.note == "keep aliases" && after?.issues?.contains { $0.title == "Switcher" && !$0.isDone } == true)
        check("nothing is executed with every step left out",
              model.recordExecution(plan.id, in: after ?? product, skipped: ["1", "2", "3"], notes: [:]) == nil)

        try? await Task.sleep(for: .milliseconds(20))
        let report = folder.appending(path: IssueReports.relativePath)
        let id = plan.id.uuidString
        try? Data("{\"steps\": [{\"plan\": \"\(id)\", \"step\": \"1\", \"summary\": \"Variables in.\"}]}".utf8).write(to: report)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        check("a reported step ticks off", model.plan(plan.id, in: product.id).map { $0.progress == (1, 2) } == true)
        try? Data("{\"steps\": [{\"plan\": \"\(id)\", \"step\": \"1\"}, {\"plan\": \"\(id)\", \"step\": \"2\"}]}".utf8).write(to: report)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let done = model.product(product.id)
        check("the last step finishes the plan and the issue it came from", model.plan(plan.id, in: product.id)?.phase == .done
              && done?.issues?.first { $0.id == issue.id }?.isDone == true, model.toast?.text ?? "")
        if let finished = model.plan(plan.id, in: product.id) { model.deletePlan(finished, from: done ?? product) }
        check("a plan can be deleted", model.product(product.id)?.plans?.isEmpty == true)

        let fullBrief = String(repeating: "Feature requirements. ", count: 600)
        model.importFeaturePlan(brief: fullBrief,
                                json: "{\"title\":\"Imported feature\",\"steps\":[{\"id\":\"1\",\"title\":\"Implement\",\"detail\":\"Acceptance: checks pass\"}]}",
                                product: model.product(product.id) ?? product)
        guard let imported = model.product(product.id)?.plans?.last else {
            return check("a web plan can be imported", false)
        }
        check("a web plan preserves the full brief and awaits review", imported.request == fullBrief && imported.phase == .ready)
        guard let executing = model.recordExecution(imported.id, in: model.product(product.id) ?? product, skipped: [], notes: [:]),
              let step = executing.steps.first else { return check("an imported plan can execute", false) }
        do {
            try PlanWorkspace.save(executing, folder: folder.path)
            let run = try PlanWorkspace.prepareTask(executing, step: step, folder: folder.path)
            let checkpoint: [String: Any] = ["plan": executing.id.uuidString, "revision": PlanWorkspace.revision(executing),
                                            "task": step.id, "run": run.uuidString, "status": "completed", "summary": "Feature implemented",
                                            "changedFiles": ["main.swift"], "checks": ["selftest: passed"], "unverified": [], "blockers": [], "nextAction": "Review"]
            let path = folder.appending(path: PlanWorkspace.path(executing) + "/checkpoints/task-1.json")
            try JSONSerialization.data(withJSONObject: checkpoint).write(to: path, options: .atomic)
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            check("checkpoint completion updates the app's saved plan", model.plan(imported.id, in: product.id)?.phase == .done)
            check("checkpoint evidence is available for review", model.planCheckpoints[product.id]?.last?.checkpoint.checks == ["selftest: passed"])
            let saved = try JSONDecoder().decode(FeaturePlan.self, from: Data(contentsOf: folder.appending(path: PlanWorkspace.path(executing) + "/plan.json")))
            check("workspace progress survives reopening", saved.phase == .done && saved.steps.first?.isDone == true)
            check("a finished task is not reviewed unless asked", !OverseerSettings().reviewTasks
                  && model.plan(imported.id, in: product.id)?.steps.first?.gate?.review == nil)
            if let finished = model.plan(imported.id, in: product.id), let task = finished.steps.first {
                model.reviewTask(finished, step: task, in: model.product(product.id) ?? product)
                let gate = model.plan(imported.id, in: product.id)?.steps.first?.gate
                check("Review on a finished task starts a review", gate?.review == .skipped && gate?.reviewSummary?.contains("test run") == true,
                      gate?.reviewSummary ?? "no gate")
            }
        } catch { check("checkpoint round trip", false, error.localizedDescription) }

        // A task that only the person can finish (a manual play test) waits as blocked until they mark it done.
        model.importFeaturePlan(brief: "Manual check", json: "{\"title\":\"Needs a person\",\"steps\":[{\"id\":\"1\",\"title\":\"Play it\"}]}",
                                product: model.product(product.id) ?? product)
        guard let manual = model.product(product.id)?.plans?.last,
              let running = model.recordExecution(manual.id, in: model.product(product.id) ?? product, skipped: [], notes: [:]),
              let first = running.steps.first else { return check("a plan for the manual check", false) }
        do {
            try PlanWorkspace.save(running, folder: folder.path)
            let run = try PlanWorkspace.prepareTask(running, step: first, folder: folder.path)
            let blocked = PlanWorkspace.Checkpoint(plan: running.id, revision: PlanWorkspace.revision(running), task: "1", run: run, status: .blocked,
                                                   summary: "Built; needs a play test", checks: ["tests: passed"], blockers: ["Manual play test"])
            try JSONEncoder().encode(blocked).write(to: folder.appending(path: PlanWorkspace.path(running) + "/checkpoints/task-1.json"))
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            check("a blocked task stays open", model.plan(running.id, in: product.id)?.phase == .executing)
            model.markTaskDone(running, step: first, in: model.product(product.id) ?? product)
            let marked = model.plan(running.id, in: product.id)
            check("the person can mark a blocked task done", marked?.phase == .done && marked?.steps.first?.summary?.hasPrefix("Marked done by you") == true)
        } catch { check("manual check round trip", false, error.localizedDescription) }

        // A finished task whose last check needs the person doesn't hold the plan: it counts as built, the check is kept,
        // and the plan finishes once the person settles it.
        model.importFeaturePlan(brief: "Locked screen", json: "{\"title\":\"Needs a check\",\"steps\":[{\"id\":\"1\",\"title\":\"Build it\"}]}",
                                product: model.product(product.id) ?? product)
        guard let locked = model.product(product.id)?.plans?.last,
              let executing = model.recordExecution(locked.id, in: model.product(product.id) ?? product, skipped: [], notes: [:]),
              let task = executing.steps.first else { return check("a plan for the person's check", false) }
        do {
            try PlanWorkspace.save(executing, folder: folder.path)
            let run = try PlanWorkspace.prepareTask(executing, step: task, folder: folder.path)
            let report = PlanWorkspace.Checkpoint(plan: executing.id, revision: PlanWorkspace.revision(executing), task: "1", run: run, status: .needsCheck,
                                                  summary: "Built", checks: ["tests: passed"], unverified: ["window checks"],
                                                  nextAction: "Unlock the Mac and run tools/selftest.sh", checkCommand: "tools/selftest.sh")
            try JSONEncoder().encode(report).write(to: folder.appending(path: PlanWorkspace.path(executing) + "/checkpoints/task-1.json"))
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            let built = model.plan(executing.id, in: product.id)
            check("a task that only needs the person's check counts as built, and the plan stays open for it",
                  built?.phase == .executing && built?.isBuilt == true && built?.checkGroups.count == 1)
            check("the product says a task needs the person's check", model.waitReasons(board: [], reviews: [])[product.id]?.contains(.check) == true)
            if let built, let step = built.steps.first { model.failTaskCheck(built, step: step, note: "Command-W did nothing", in: model.product(product.id) ?? product) }
            let fixing = model.plan(executing.id, in: product.id)
            check("a failed check adds a step that fixes it", fixing?.steps.map(\.id) == ["1", "1f"] && fixing?.taskToContinue == nil && fixing?.isBuilt == false)
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            check("the old report doesn't ask for the failed check again", model.plan(executing.id, in: product.id)?.checkGroups.isEmpty == true)
            model.updatePlan(executing.id, in: product.id) { $0 = built ?? $0 }
            if let built, let step = built.steps.first { model.markTaskDone(built, step: step, in: model.product(product.id) ?? product) }
            check("the plan finishes when the person's check passes", model.plan(executing.id, in: product.id)?.phase == .done)
        } catch { check("the person's check round trip", false, error.localizedDescription) }

        // Starting a task records its agent on the step. This trapped (reading the portfolio while writing it) in 0.18.1.
        model.importFeaturePlan(brief: "Start a task", json: "{\"title\":\"Start me\",\"steps\":[{\"id\":\"1\",\"title\":\"Build\"}]}",
                                product: model.product(product.id) ?? product)
        guard let startable = model.product(product.id)?.plans?.last,
              let started = model.recordExecution(startable.id, in: model.product(product.id) ?? product, skipped: [], notes: [:]) else {
            return check("a plan to start", false)
        }
        // An agent that is not installed: the step is updated, then the launch stops without opening a terminal.
        let missing = "forgedeck-selftest-no-such-agent"
        model.startNextPlanTask(started, in: model.product(product.id) ?? product, program: missing)
        check("starting a task records its agent without crashing", model.plan(started.id, in: product.id)?.steps.first?.agent == missing,
              model.toast?.text ?? "")
        model.startNextPlanTask(started, in: model.product(product.id) ?? product, program: missing, model: "selftest-model")
        check("a model picked for a task is kept on the task for its next run", model.plan(started.id, in: product.id)?.steps.first?.model == "selftest-model")
        model.startNextPlanTask(started, in: model.product(product.id) ?? product, program: missing)
        check("starting it again on the same agent keeps the picked model", model.plan(started.id, in: product.id)?.steps.first?.model == "selftest-model")

        // Finished plans stay in the history until deleted, newest first, on the Work tab and the ForgeMaster page.
        let history = PlanHistory.done(model.product(product.id)?.plans ?? [])
        check("a finished plan stays in the history", !history.isEmpty && history.allSatisfy { $0.phase == .done }
              && PlanHistory.entries(model.activeProducts).contains { $0.plan.id == history[0].id })

        // Waiting on you says why: an agent's question outranks a plan to review.
        let asking = AgentBoardRow(id: "selftest", productID: product.id, productName: product.name, planID: nil, planName: "", stepID: "1", stepTitle: "Build",
                                   program: "claude", state: .waitingOnYou("Keep it?"), since: .now)
        let reasons = model.waitReasons(board: [asking], reviews: [ReviewItem(id: "plan-x", kind: .plan, product: product, title: "Plan", detail: "", tab: .plans)])
        check("Waiting on you shows why, most urgent first", reasons[product.id] == [.asks, .plan],
              reasons[product.id].map { "\($0)" } ?? "none")
    }

    /// The overseer on a real project, without starting a real agent: a session stopped at its usage limit, the
    /// check command before a task counts, a review's finding, ForgeMaster's answer (scripted), requests, and the queue.
    private static func overseerChecks(model: AppModel) async {
        struct Scripted: ProcessRunning {
            let output: String
            func run(_ request: ProcessRequest) async throws -> ProcessResult { ProcessResult(exitCode: 0, stdout: output) }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-overseer-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "selftest-overseer")
        let request = GenesisRequest(name: "Selftest Overseer", idea: "", parent: root.path, folder: "selftest-overseer", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil, let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
            return check("a product for the overseer checks", false)
        }
        model.overseerSettings = OverseerSettings()
        model.overseerSettings.reviewTasks = false
        model.importFeaturePlan(brief: "Saves", json: #"{"title":"Saves","steps":[{"id":"1","title":"Build"},{"id":"2","title":"Polish"}]}"#, product: product)
        guard let imported = model.product(product.id)?.plans?.last,
              let plan = model.recordExecution(imported.id, in: model.product(product.id) ?? product, skipped: [], notes: [:]) else {
            return check("a running plan for the overseer checks", false)
        }
        func current() -> FeaturePlan? { model.plan(plan.id, in: product.id) }
        func step(_ id: String) -> FeaturePlan.Step? { current()?.steps.first { $0.id == id } }
        func write(_ checkpoint: PlanWorkspace.Checkpoint) {
            try? JSONEncoder().encode(checkpoint).write(to: folder.appending(path: PlanWorkspace.path(plan) + "/checkpoints/task-\(checkpoint.task).json"))
        }
        do { try PlanWorkspace.save(plan, folder: folder.path) } catch { return check("plan files for the overseer checks", false, error.localizedDescription) }

        // An agent that stopped at its usage limit, on a plan that does not continue on its own: a suggestion, nothing started.
        let limit = "■ You've hit your usage limit. Upgrade to Pro or try again at 3:05 PM."
        guard let first = try? PlanWorkspace.prepareTask(plan, step: plan.steps[0], folder: folder.path),
              let launch = TerminalLaunch.command(["/bin/echo", limit], kind: .agent, title: "Task: Build · Selftest", in: folder.path) else {
            return check("a task session for the overseer", false)
        }
        let stopped = model.terminals.open(launch, productID: product.id, checkoutID: product.primaryCheckout?.id)
        model.taskRuns[stopped.id] = TaskRun(productID: product.id, planID: plan.id, stepID: "1", program: "codex", run: first, sessionID: stopped.id)
        _ = await wait(5) { !stopped.isRunning }
        await model.superviseTick()
        check("a session that stopped at its usage limit reads as out of usage", model.agentStates[stopped.id]?.state.title == "Out of usage",
              model.agentStates[stopped.id].map { "\($0.state)" } ?? "no state")
        check("a plan that doesn't continue on its own gets a suggestion, and nothing starts",
              model.agentBoard.contains { $0.sessionID == stopped.id && $0.suggestion != nil } && model.taskRuns.count == 1)
        check("the overseer writes what the agents are doing for the CLI", OverseerStatus.read(model.store.location)?.rows.contains { $0.state == "Out of usage" } == true)

        // Any agent in a terminal here is watched, not only plan tasks: a stand-in named like an agent, started as Start Agent would.
        let standIn = folder.appending(path: ".selftest-bin/codex")
        try? FileManager.default.createDirectory(at: standIn.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("#!/bin/sh\necho 'Do you want to make this edit to Shop.luau?'\nsleep 30\n".utf8).write(to: standIn)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path)
        if let free = TerminalLaunch.command([standIn.path], kind: .agent, title: "Codex · \(product.name)", in: folder.path) {
            let session = model.terminals.open(free, productID: product.id, checkoutID: product.primaryCheckout?.id)
            _ = await wait(3) { session.text.contains("Do you want") }
            await model.superviseTick()
            let row = model.agentBoard.first { $0.sessionID == session.id }
            check("an agent started outside a plan shows on the ForgeMaster board", row?.isSession == true && row?.program == "codex"
                  && row?.stepTitle == "Codex" && model.agentSessions[session.id] == "codex", row.map { "\($0)" } ?? "no row")
            // Quiet for two minutes at a permission prompt: read from the terminal, with no report from the agent.
            model.tailStamps[session.id] = (model.tailStamps[session.id]?.hash ?? 0, Date.now.addingTimeInterval(-120))
            await model.superviseTick()
            check("a quiet agent at a question is waiting on you, read from its terminal",
                  model.agentStates[session.id]?.state.title == "Waiting on you", model.agentStates[session.id].map { "\($0.state)" } ?? "no state")
            model.terminals.close(session)
            await model.superviseTick()
            check("a closed agent session leaves the board", !model.agentBoard.contains { $0.sessionID == session.id } && model.agentSessions[session.id] == nil)
        } else {
            check("a stand-in agent session starts", false)
        }

        // Set to wait, continuing on its own: the task waits for the reset the agent printed.
        model.terminals.close(stopped)
        model.updatePlan(plan.id, in: product.id) { $0.autoContinue = true; $0.onLimit = "wait" }
        let again = model.terminals.open(launch, productID: product.id, checkoutID: product.primaryCheckout?.id)
        model.taskRuns[again.id] = TaskRun(productID: product.id, planID: plan.id, stepID: "1", program: "codex", run: UUID(), sessionID: again.id)
        _ = await wait(5) { !again.isRunning }
        await model.superviseTick()
        let until = step("1")?.waitUntil
        check("a task set to wait waits for the reset time the agent printed",
              until.map { Calendar.current.component(.hour, from: $0) == 15 && Calendar.current.component(.minute, from: $0) == 5 } == true)
        model.terminals.close(again)
        await model.superviseTick()
        check("a waiting task stays on the board after its terminal closes", model.agentBoard.contains { $0.id == "wait-\(plan.id)" })
        model.updatePlan(plan.id, in: product.id) { plan in
            plan.autoContinue = nil
            plan.onLimit = nil
            plan.steps[0].waitUntil = nil
        }

        // A finished task is read by the overseer's tick even with no file watch running (another agent's watch
        // replaced it, or it timed out), and a summary that names token patterns still counts, masked.
        model.agentFileWatches[product.id]?.cancel()
        model.agentFileWatches[product.id] = nil
        if let run = try? PlanWorkspace.prepareTask(current()!, step: step("1")!, folder: folder.path),
           let idle = TerminalLaunch.command(["/bin/sleep", "30"], kind: .agent, title: "Task: Build · Selftest", in: folder.path) {
            let session = model.terminals.open(idle, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.taskRuns[session.id] = TaskRun(productID: product.id, planID: plan.id, stepID: "1", program: "claude", run: run, sessionID: session.id)
            await model.superviseTick()
            write(.init(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: run, status: .completed,
                        summary: "The scan refuses TOKEN=abcdef123456 assignments", checks: ["swift test: passed"]))
            await model.superviseTick()
            check("the overseer reads a finished task's checkpoint with no file watch running", step("1")?.isDone == true,
                  model.planCheckpointProblems[product.id]?.last?.problem ?? "not read")
            check("a checkpoint naming a token pattern counts, with the value masked",
                  step("1")?.summary?.contains("abcdef123456") == false && model.planCheckpointProblems[product.id]?.isEmpty != false)
            model.terminals.close(session)
            await model.superviseTick()
            model.updatePlan(plan.id, in: product.id) { plan in
                plan.steps[0].doneAt = nil
                plan.steps[0].summary = nil
            }
        } else {
            check("a task session for the checkpoint poll", false)
        }

        // Pause presses Esc in the task's terminal and the overseer leaves it alone; Resume types the carry-on line.
        if let catLaunch = TerminalLaunch.command(["/bin/cat"], kind: .agent, title: "Task: Pause · Selftest", in: folder.path) {
            let session = model.terminals.open(catLaunch, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.taskRuns[session.id] = TaskRun(productID: product.id, planID: plan.id, stepID: "1", program: "claude", run: UUID(), sessionID: session.id)
            try? await Task.sleep(for: .milliseconds(400))
            model.pauseTask(current()!, in: model.product(product.id) ?? product)
            let escaped = await wait(5) { session.text.contains("^[") }
            check("Pause sends Esc to the running task and marks it paused", model.isTaskPaused(current()!) && escaped, session.text)
            model.resumeTask(current()!, in: model.product(product.id) ?? product)
            let resumed = await wait(5) { session.text.contains("Resume task 1 where you stopped") }
            check("Resume tells the agent to carry on in the same session", !model.isTaskPaused(current()!) && resumed, session.text)
            model.terminals.close(session)
            await model.superviseTick()
            check("a closed task forgets its pause", model.pausedTasks.isEmpty && model.runningTask(current()!) == nil)
        }

        // The check command runs before a reported task counts.
        var recipe = ActionRecipe()
        recipe.label = "Run Tests"
        recipe.executable = "true"
        recipe.isApproved = true
        model.update(product.id) { $0.recipes.append(recipe); $0.checkRecipeID = recipe.id }
        model.overseerSettings.reviewTasks = false
        if let run = try? PlanWorkspace.prepareTask(current()!, step: step("1")!, folder: folder.path) {
            write(.init(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "1", run: run, status: .completed, summary: "Built", checks: ["swift test: passed"]))
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            check("a reported task waits for the check command", step("1")?.isDone == false)
            let counted = await wait(15) { step("1")?.isDone == true }
            check("it counts once the check command passes", counted && step("1")?.gate?.verifySummary == "Run Tests passed", step("1")?.gate?.line ?? "no gate")
        }
        model.update(product.id) { $0.recipes = $0.recipes.map { var r = $0; if r.id == recipe.id { r.executable = "false" }; return r } }
        guard let second = try? PlanWorkspace.prepareTask(current()!, step: step("2")!, folder: folder.path) else { return check("task 2 starts", false) }
        write(.init(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "2", run: second, status: .completed, summary: "Polished", checks: ["swift test: passed"]))
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let failed = await wait(15) { step("2")?.gate?.verify == .failed }
        check("a failed check keeps the task open, even though the agent said done", failed && step("2")?.isDone == false, step("2")?.gate?.line ?? "")

        // A review with an important finding adds a step right after the task.
        model.setGate(product.id, planID: plan.id, stepID: "2", run: second) { gate in
            gate.verify = .passed
            gate.review = .running
            gate.reviewer = "codex"
            gate.reviewStarted = Date.now.addingTimeInterval(-2)
        }
        let review = #"{"plan":"\#(plan.id.uuidString)","task":"2","run":"\#(second.uuidString)","verdict":"changes","findings":[{"severity":"important","file":"Sources/Save.swift","summary":"Saves are lost when the app quits mid-write"}]}"#
        let reviewURL = folder.appending(path: TaskReview.path(plan, step: step("2")!))
        try? FileManager.default.createDirectory(at: reviewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(review.utf8).write(to: reviewURL)
        await model.superviseTick()
        let fixed = await wait(5) { step("2")?.isDone == true }
        check("a review's important finding adds a fix step after the task, and the task counts",
              fixed && current()?.steps.map(\.id) == ["1", "2", "2r"] && step("2r")?.reviewOf == "2", current()?.steps.map(\.id).joined(separator: ",") ?? "")

        // ForgeMaster (scripted) answers a stopped task from the product's memory, typed into its terminal.
        model.forgeMasterRunner = Scripted(output: #"Here it is: {"answer": "Use the shared SaveService.", "source": "product memory"}"#)
        model.update(product.id) { $0.memory = [MemoryNote(text: "All saves go through SaveService.", kind: .rule)] }
        if let fixStep = step("2r"), let run = try? PlanWorkspace.prepareTask(current()!, step: fixStep, folder: folder.path),
           let cat = TerminalLaunch.command(["/bin/cat"], kind: .agent, title: "Task: Fix · Selftest", in: folder.path) {
            write(.init(plan: plan.id, revision: PlanWorkspace.revision(plan), task: "2r", run: run, status: .blocked, summary: "Two save paths",
                        nextAction: "Should saves go through SaveService or a new module?"))
            let session = model.terminals.open(cat, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.taskRuns[session.id] = TaskRun(productID: product.id, planID: plan.id, stepID: "2r", program: "codex", run: run, sessionID: session.id)
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            await model.superviseTick()
            check("ForgeMaster answers a stopped task from earlier decisions, in its terminal",
                  await wait(5) { session.text.contains("answers from product memory: Use the shared SaveService.") }, session.text)
            check("the answer is noted on the task", step("2r")?.overseerNotes?.last?.hasPrefix("Answered") == true)
            model.terminals.close(session)
        }
        model.forgeMasterRunner = Scripted(output: "I don't know.")
        check("an answer that names no source is no answer", ForgeMaster.parseAnswer("I don't know.", sources: []) == nil)
        model.forgeMasterRunner = nil

        // Answering an agent from away: `forgedeck reply` finds the one terminal waiting on you and types the answer.
        if let cat = TerminalLaunch.command(["/bin/cat"], kind: .agent, title: "Agent · Away", in: folder.path) {
            let session = model.terminals.open(cat, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.agentStates[session.id] = AgentStatus(state: .waitingOnYou("Use the shared module?"), since: .now)
            if case .success(let found) = model.waitingTerminal(ref: product.slug) {
                check("a reply by product goes to the terminal that waits on you", found.id == session.id)
            } else {
                check("a reply by product goes to the terminal that waits on you", false)
            }
            let sent = model.replyToAgent(["product": .string(product.slug), "answer": .string("yes, the shared one")], source: "remote", from: "a remote session")
            let typed = await wait(5) { session.text.contains("yes, the shared one") }
            check("the answer is typed into the waiting agent", sent.ok && typed, sent.error ?? session.text)
            let secret = model.replyToAgent(["session": .string(session.id.uuidString), "answer": .string("ghp_" + String(repeating: "x", count: 30))],
                                            source: "remote", from: "a remote session")
            check("an answer that looks like a secret is refused", !secret.ok)
            let other = model.terminals.open(cat, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.agentStates[other.id] = AgentStatus(state: .waitingOnYou("Which file?"), since: .now)
            if case .failure(let why) = model.waitingTerminal(ref: product.slug) {
                check("two waiting terminals in one product ask which, never guess", why.description.contains("wait on you"))
            } else {
                check("two waiting terminals in one product ask which, never guess", false)
            }
            model.agentStates[session.id] = nil
            model.agentStates[other.id] = nil
            model.terminals.close(session)
            model.terminals.close(other)
        }

        // A request from the command line or a remote session.
        model.sheet = nil
        try? OverseerInbox.add(.init(kind: .groups, groups: [product.slug: "Selftest Group"], source: "remote"), location: model.store.location)
        await model.importOverseerInbox()
        var waiting = false
        if case .groupProposals = model.sheet { waiting = true }
        check("suggested groups wait for you before anything moves", waiting && model.groupProposals.count == 1 && model.product(product.id)?.group != "Selftest Group")
        model.applyGroupProposals([product.id])
        check("accepting them moves the product", model.product(product.id)?.group == "Selftest Group" && model.sheet == nil)
        check("the request file is used up", OverseerInbox.pending(model.store.location).items.isEmpty)

        // The queue, set for later, starts nothing now.
        if let queued = current() {
            model.queuePlan(queued, in: model.product(product.id) ?? product)
            check("a running plan can be queued", model.isQueued(plan.id))
            model.startQueue(at: Date.now.addingTimeInterval(3_600))
            await model.superviseTick()
            check("a queue set for later starts nothing now", !model.taskRuns.values.contains { $0.planID == plan.id } && model.overseerSettings.queueActive)
            model.stopQueue()
            model.unqueue(plan.id)
            check("a plan leaves the queue", !model.isQueued(plan.id) && !model.overseerSettings.queueActive)
        }
        model.overseerSettings = OverseerSettings()
    }

    /// The agent's done report moves an item it was started on to Done, and a reopened item stays open.
    private static func issueReportChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-issues-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = GenesisRequest(name: "Selftest Issues", idea: "", parent: root.path, folder: "selftest-issues", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil,
              let product = model.products.first(where: { $0.checkouts.first?.path == root.appending(path: "selftest-issues").path }) else {
            return check("a product for the issue checks", false)
        }
        model.addIssue("fix the export", to: product)
        model.addIssue("left alone", to: product)
        guard let issues = model.product(product.id)?.issues, let target = issues.first(where: { $0.title == "fix the export" }),
              let other = issues.first(where: { $0.title == "left alone" }) else { return check("issues are added", false) }
        model.updateIssue(target.id, in: product) { $0.startedAt = .now.addingTimeInterval(-60); $0.startedWith = "claude" }
        let file = root.appending(path: "selftest-issues").appending(path: IssueReports.relativePath)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let report = "{\"done\": [{\"id\": \"\(target.id.uuidString)\", \"summary\": \"Export keeps the last row.\"}, {\"id\": \"\(other.id.uuidString)\"}]}"
        try? Data(report.utf8).write(to: file)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let after = model.product(product.id)?.issues ?? []
        let closed = after.first { $0.id == target.id }
        check("the agent's done report moves the item to Done", closed?.isDone == true && closed?.doneBy == "claude"
              && closed?.doneSummary == "Export keeps the last row.")
        check("a toast says the agent finished it", model.toast?.text.contains("finished \u{201C}fix the export\u{201D}") == true, model.toast?.text ?? "")
        check("an item no agent was started on stays open", after.first { $0.id == other.id }?.isDone == false)
        if let closed { model.setIssueDone(closed, false, in: product) }
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        check("an item reopened after the report stays open", model.product(product.id)?.issues?.first { $0.id == target.id }?.isDone == false)

        // Issue Notes: the floating panel adds straight to the product it was opened for, and can take a note back.
        model.openNotesPanel(for: model.product(product.id))
        check("Issue Notes opens a panel that floats above other apps", NotesPanelController.shared.isVisible
              && NotesPanelController.shared.window?.level == .floating && model.notesProduct?.id == product.id)
        check("an empty note adds nothing", !model.addNote("   "))
        model.addNote("Save button overlaps the footer\nOn the settings page at 1050 wide")
        let note = model.product(product.id)?.issues?.first
        check("a note becomes an open issue: first line the title, the rest notes", note?.title == "Save button overlaps the footer"
              && note?.notes == "On the settings page at 1050 wide" && note?.isDone == false && model.notesAdded.first?.issueID == note?.id)
        if let entry = model.notesAdded.first { model.undoNote(entry) }
        check("taking a note back removes the issue", model.product(product.id)?.issues?.contains { $0.id == note?.id } == false && model.notesAdded.isEmpty)
        NotesPanelController.shared.hide()
    }

    /// Remote Mac, both ends in one app: SSH is replaced by a runner that hands stdin to the host side, as
    /// `forgedeck remote serve` does. Pairing needs the code on screen; calls need the token; revoking ends access.
    private static func remoteMacChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-remotemac-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = GenesisRequest(name: "Selftest Remote", idea: "", parent: root.path, folder: "selftest-remote", starter: GenesisStarter.find("empty"))
        guard await model.createProject(request) == nil,
              let product = model.products.first(where: { $0.checkouts.first?.path == root.appending(path: "selftest-remote").path }) else {
            return check("a product for the Remote Mac checks", false)
        }
        // A product opens on Work while a plan runs, and on Overview otherwise.
        model.open(product)
        check("a product with no running plan opens on Overview", model.productTab == .overview)
        var running = FeaturePlan(request: "Selftest running plan")
        running.phase = .executing
        running.steps = [.init(id: "S01", title: "S01 · First"), .init(id: "S02", title: "Second")]
        model.update(product.id) { $0.plans = [running] }
        model.route = .overview
        model.open(product)
        check("a product with a running plan opens on Work", model.productTab == .plans)
        check("a step's title doesn't repeat its id", running.steps[0].shownTitle == "First" && running.number(of: running.steps[1]) == 2)
        model.open(product, tab: .mcp)
        check("a chosen tab still wins over Work", model.productTab == .mcp)
        model.update(product.id) { $0.plans = [] }

        let saved = model.remoteClient
        model.remoteClient = RemoteMacClient(runner: RemoteLoopback(model: model))
        defer { model.remoteClient = saved }

        await model.pairRemote(alias: "selftest.local", code: "ABCDE-23456")
        check("pairing without a code on the host is refused", model.remoteHost == nil && model.pairedMacs.isEmpty, model.toast?.text ?? "")
        model.startPairing()
        guard let code = model.livePairingCode else { return check("Pair a Mac shows a code", false) }
        check("Pair a Mac shows a ten-character one-time code", code.code.count == 10 && code.attemptsLeft == 5)
        let wrong = String(code.code.reversed()) == code.code ? "ZZZZZZZZZZ" : String(code.code.reversed())
        await model.pairRemote(alias: "selftest.local", code: wrong)
        check("a wrong code is refused and counts down", model.remoteHost == nil && model.livePairingCode?.attemptsLeft == 4, model.toast?.text ?? "")
        await model.pairRemote(alias: "selftest.local", code: code.display.lowercased())
        guard let link = model.remoteHost, let mac = model.pairedMacs.first(where: { $0.id == link.deviceID }) else {
            return check("the right code pairs the Macs", false, model.toast?.text ?? "")
        }
        let token = try? model.keychain.read(link.tokenLocator)
        check("the right code pairs the Macs, once", model.livePairingCode == nil && token != nil)
        check("the host keeps only the token's hash", token.map { RemotePairing.hash($0) == mac.tokenHash && !mac.tokenHash.contains($0) } == true)
        let portfolioText = (try? String(contentsOf: model.store.location.portfolioURL, encoding: .utf8)) ?? ""
        check("the token is not in portfolio.json", token.map { !portfolioText.contains($0) } == true)
        check("the paired Mac reads the host's products", model.remoteProducts.contains { $0.slug == product.slug }, model.remoteProblem ?? "")

        _ = await model.addRemoteIssue("Selftest remote note\nfrom the other Mac", slug: product.slug)
        check("an issue sent from the paired Mac lands in the host's list",
              model.product(product.id)?.issues?.first?.title == "Selftest remote note", model.toast?.text ?? "")
        // The full view: the host's products with plans, each task's status, and the access it gave this Mac.
        var shared = FeaturePlan(request: "Selftest remote plan")
        shared.phase = .executing
        shared.steps = [.init(id: "S01", title: "S01 · Remote first"), .init(id: "S02", title: "Remote second")]
        model.update(product.id) { $0.plans = [shared] }
        await model.refreshRemote()
        let seen = model.remoteProduct(product.slug)
        check("the paired Mac sees the host's plans with each task's status and title",
              seen?.plans.first?.steps.first?.title == "Remote first" && seen?.plans.first?.steps.first?.status != nil
                && model.remoteAccess == .run, model.remoteProblem ?? "")
        check("the remote product shows above this Mac's products in the sidebar", model.remoteSnapshot?.products.isEmpty == false)
        model.openRemote(product.slug)
        check("a remote product opens its own page", model.route == .remote(product.slug))
        _ = await model.remoteAct("plan.step.edit", ["product": .string(product.slug), "plan": .string(shared.id.uuidString),
                                                     "step": .string("S02"), "title": .string("Remote second, sharper")], key: "selftest-edit")
        check("the paired Mac edits a step on the host", model.product(product.id)?.plans?.first?.steps.last?.title == "Remote second, sharper",
              model.toast?.text ?? "")
        _ = await model.remoteAct("plan.set_auto_continue", ["product": .string(product.slug), "plan": .string(shared.id.uuidString),
                                                             "autoContinue": .bool(true)], key: "selftest-auto")
        check("with Run plans the paired Mac changes how the plan runs", model.product(product.id)?.plans?.first?.autoContinue == true,
              model.toast?.text ?? "")
        model.setAccess(.view, for: mac)
        let viewOnly = await model.remoteCall("remote.issue.add", ["product": .string(product.slug), "text": .string("Not allowed")])
        check("See only refuses adding work, and says which access allows it",
              !viewOnly.ok && viewOnly.error?.contains(RemoteAccess.addWork.title) == true, viewOnly.error ?? "")
        model.setAccess(.addWork, for: mac)
        let addOnly = await model.remoteCall("plan.pause", ["product": .string(product.slug), "plan": .string(shared.id.uuidString)])
        check("Add work refuses pausing a plan", !addOnly.ok && addOnly.error?.contains(RemoteAccess.run.title) == true, addOnly.error ?? "")
        model.setAccess(.run, for: mac)
        model.update(product.id) { $0.plans = [] }
        model.route = .overview

        // Plans and prompts from the paired Mac.
        let planJSON = #"{"title": "Selftest remote plan from JSON", "steps": [{"id": "1", "title": "First remote task"}]}"#
        let added = await model.remoteCall("remote.plan.add", ["product": .string(product.slug), "plan": .string(planJSON)])
        check("the paired Mac adds a plan, ready to review on the host",
              added.ok && model.product(product.id)?.plans?.contains { $0.name == "Selftest remote plan from JSON" && $0.phase == .ready } == true,
              added.error ?? "")
        let again = await model.remoteCall("remote.plan.add", ["product": .string(product.slug), "plan": .string(planJSON)])
        check("the same plan twice is refused", !again.ok)
        let noGoal = await model.remoteCall("remote.plan.new", ["product": .string(product.slug), "goal": .string("  ")])
        check("a plan with no goal is refused before an agent starts", !noGoal.ok && noGoal.error?.contains("goal") == true, noGoal.error ?? "")
        let noAgent = await model.remoteCall("remote.agent.send", ["product": .string(product.slug), "text": .string("keep going")])
        check("a prompt for a running agent needs one running in that product", !noAgent.ok && noAgent.error?.contains("No agent is running") == true,
              noAgent.error ?? "")
        let demoPrompt = await model.remoteCall("remote.prompt", ["product": .string(model.products.first { $0.isDemo }?.slug ?? "none"), "prompt": .string("hi")])
        check("a prompt for a demo product is refused", !demoPrompt.ok)
        model.setAccess(.addWork, for: mac)
        let addWorkNew = await model.remoteCall("remote.plan.new", ["product": .string(product.slug), "goal": .string("Selftest goal")])
        check("Add work can't have an agent draft a plan or take a prompt", !addWorkNew.ok && addWorkNew.error?.contains(RemoteAccess.run.title) == true,
              addWorkNew.error ?? "")
        model.setAccess(.run, for: mac)
        model.update(product.id) { $0.plans = [] }

        // Terminals: the paired Mac sees each one, an agent's last lines but not a shell's, and types into the agent it picks.
        let folder = root.appending(path: "selftest-remote").path
        if let agentLaunch = TerminalLaunch.command(["/bin/cat"], kind: .agent, title: "Prompt from Selftest", in: folder),
           let shellLaunch = TerminalLaunch.command(["/bin/cat"], kind: .command, title: "Selftest shell", in: folder) {
            let agent = model.terminals.open(agentLaunch, productID: product.id, checkoutID: product.primaryCheckout?.id)
            model.agentSessions[agent.id] = "claude"
            let shell = model.terminals.open(shellLaunch, productID: product.id, checkoutID: product.primaryCheckout?.id)
            shell.send("selftest-shell-line\r")
            _ = await wait(5) { shell.text.contains("selftest-shell-line") }
            await model.refreshRemote()
            let listed = model.remoteProduct(product.slug)?.terminals ?? []
            let seenAgent = listed.first { $0.id == agent.id.uuidString }, seenShell = listed.first { $0.id == shell.id.uuidString }
            check("the paired Mac sees the product's terminals, agents as agents", seenAgent?.agent == "claude" && seenAgent?.running == true
                  && seenShell?.agent == nil, "\(listed.map(\.title))")
            check("a shell's output is not sent to the paired Mac", seenShell?.tail == nil)
            let sent = await model.remoteCall("remote.agent.send", ["product": .string(product.slug), "text": .string("selftest-remote-prompt"),
                                                                    "terminal": .string(String(agent.id.uuidString.prefix(8)))])
            let arrived = await wait(5) { agent.text.contains("selftest-remote-prompt") }
            check("a prompt goes into the agent the paired Mac picked", sent.ok && arrived,
                  sent.error ?? agent.text)
            let intoShell = await model.remoteCall("remote.agent.send", ["product": .string(product.slug), "text": .string("ls"),
                                                                         "terminal": .string(String(shell.id.uuidString.prefix(8)))])
            check("the paired Mac can't type into a shell by naming it", !intoShell.ok && !shell.text.contains("\nls"), intoShell.error ?? "")
            await model.refreshRemote()
            let tail = model.remoteProduct(product.slug)?.terminals?.first { $0.id == agent.id.uuidString }?.tail ?? []
            check("an agent's last lines reach the paired Mac", tail.contains { $0.contains("selftest-remote-prompt") }, "\(tail)")
            model.terminals.close(agent)
            model.terminals.close(shell)
            model.agentSessions[agent.id] = nil
        } else {
            check("terminals for the Remote Mac checks", false)
        }

        // A plan from a prompt that starts unattended once written. The product's agent is one that isn't installed, so
        // the task is recorded and no terminal opens.
        let missingAgent = "forgedeck-selftest-no-such-agent"
        model.update(product.id) { $0.agentProgram = missingAgent }
        if let unattended = model.beginPlan("Selftest unattended plan", issue: nil, in: model.product(product.id) ?? product) {
            model.updatePlan(unattended.id, in: product.id) { $0.startWhenReady = true; $0.autoContinue = true }
            await model.refreshRemote()
            check("the paired Mac sees a plan that will run unattended once written",
                  model.remoteProduct(product.slug)?.plans.first { $0.id == unattended.id }?.startWhenReady == true)
            let planFile = root.appending(path: "selftest-remote").appending(path: FeaturePlans.relativePath)
            try? FileManager.default.createDirectory(at: planFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(#"{"plan": "\#(unattended.id.uuidString)", "title": "Unattended", "steps": [{"id": "1", "title": "First"}, {"id": "2", "title": "Second"}]}"#.utf8).write(to: planFile)
            await model.reloadAgentFiles(model.product(product.id) ?? product)
            let after = model.plan(unattended.id, in: product.id)
            check("a plan asked to start when written is approved and started unattended as soon as it is written",
                  after?.phase == .executing && after?.autoContinue == true && after?.startWhenReady == nil
                    && model.toast?.text.contains("\(missingAgent) is not installed") == true,
                  "\(after?.phase.rawValue ?? "none") \(model.toast?.text ?? "")")
        } else {
            check("a plan for the unattended check", false)
        }
        model.update(product.id) { $0.agentProgram = nil; $0.plans = [] }

        // Secrets: refused until the host accepts them from this Mac; then values land in its Keychain, names only in its files.
        var coolify = VariableDraft()
        coolify.key = "COOLIFY_TOKEN_SELFTEST"
        coolify.value = "coolify-selftest-value"
        coolify.scope = .global
        coolify.sharedWith = [product.id]
        _ = model.saveVariable(coolify)
        let toSend = RemoteSecretSync.select(model.portfolio, products: [product.slug]).filter { $0.key == "COOLIFY_TOKEN_SELFTEST" }
        let refusedSecrets = await model.sendSecrets(toSend)
        check("secrets are refused until the host accepts them from this Mac", refusedSecrets == nil && model.toast?.text.contains("Accept Secrets") == true,
              model.toast?.text ?? "")
        if let current = model.pairedMacs.first(where: { $0.id == mac.id }) { model.setAcceptsSecrets(true, for: current) }
        let sentSecrets = await model.sendSecrets(toSend)
        check("with Accept Secrets on, the host stores what the paired Mac sends", sentSecrets?.contains("stored 1 secret") == true, model.toast?.text ?? "")
        model.saveNow()
        let afterSecrets = [model.store.location.portfolioURL, model.store.location.cacheURL].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        check("a sent secret's value is not in the saved files", !afterSecrets.contains("coolify-selftest-value"))

        // Transfer to Remote Mac: a product's folder, packed here and unpacked there, with its record.
        let source = root.appending(path: "selftest-transfer")
        let fm = FileManager.default
        for (path, text) in [("README.md", "# Transfer"), ("src/app.js", "console.log(1)"), ("node_modules/left/index.js", "x"),
                             (".env", "API_KEY=selftest-env-secret"), (".env.example", "API_KEY="), ("empty/.keep", "")] {
            let file = source.appending(path: path)
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file)
        }
        try? fm.createSymbolicLink(atPath: source.appending(path: "readme-link").path, withDestinationPath: "README.md")
        var moving = Product(name: "Selftest Transfer")
        moving.slug = Slug.unique("selftest-transfer", taken: Set(model.portfolio.products.map(\.slug)))
        var checkout = LocalCheckout()
        checkout.name = "selftest-transfer"
        checkout.path = source.path
        moving.checkouts = [checkout]
        moving.issues = ProductIssues.make(from: "Carry this issue").map { [$0] }
        model.portfolio.products.append(moving)
        if let prepared = try? ProjectTransfer.prepare(moving) {
            let entries = Set(prepared.folders.first?.scan.entries ?? [])
            check("a transfer leaves out node_modules and .env but keeps .env.example and empty folders",
                  !entries.contains { $0.contains("node_modules") } && !entries.contains("selftest-transfer/.env")
                    && entries.contains("selftest-transfer/.env.example") && entries.contains("selftest-transfer/empty")
                    && prepared.skippedEnvFiles == [".env"], "\(entries.sorted())")
            await model.transfer(prepared)
            check("a product the other Mac already has is not transferred over it", model.toast?.text.contains("already has") == true, model.toast?.text ?? "")
            // As on another Mac: the product isn't there yet. Its projects folder is a temporary one.
            let destination = root.appending(path: "selftest-destination")
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let savedParent = UserDefaults.standard.string(forKey: "genesis.parent")
            UserDefaults.standard.set(destination.path, forKey: "genesis.parent")
            model.portfolio.products.removeAll { $0.id == moving.id }
            await model.transfer(prepared)
            if let savedParent { UserDefaults.standard.set(savedParent, forKey: "genesis.parent") } else { UserDefaults.standard.removeObject(forKey: "genesis.parent") }
            let landed = model.product(moving.id)
            let folder = destination.appending(path: "selftest-transfer")
            check("a transferred product lands under the other Mac's projects folder with its record",
                  landed?.checkouts.first?.path == folder.path && landed?.issues?.first?.title == "Carry this issue", model.toast?.text ?? "")
            check("its files arrive, with symlinks as links and empty folders kept",
                  fm.fileExists(atPath: folder.appending(path: "src/app.js").path) && fm.fileExists(atPath: folder.appending(path: ".env.example").path)
                    && (try? fm.destinationOfSymbolicLink(atPath: folder.appending(path: "readme-link").path)) == "README.md"
                    && fm.fileExists(atPath: folder.appending(path: "empty").path))
            check("node_modules and .env files stay behind",
                  !fm.fileExists(atPath: folder.appending(path: "node_modules").path) && !fm.fileExists(atPath: folder.appending(path: ".env").path))
            let leftovers = ((try? fm.contentsOfDirectory(atPath: destination.path)) ?? []).filter { $0.hasPrefix(".forgedeck-incoming") }
            check("nothing is left in staging, and no ticket stays open", leftovers.isEmpty && model.incomingTransfers.isEmpty, "\(leftovers)")
            check("the copy on the sending Mac is unchanged", fm.fileExists(atPath: source.appending(path: ".env").path)
                  && fm.fileExists(atPath: source.appending(path: "node_modules/left/index.js").path))
            let forged = model.dispatchIPC(IPCRequest(method: ProjectTransfer.partMethod, params: [
                "device": .string(link.deviceID.uuidString), "token": .string(token ?? ""), "ticket": .string(RemotePairing.makeToken()), "part": .int(1)]))
            check("a part with a ticket the host never gave is refused", !forged.ok)
            model.portfolio.products.removeAll { $0.id == moving.id }
        } else {
            check("a product to transfer", false)
        }

        let refused = await model.remoteCall("terminal.send", ["product": .string(product.slug), "text": .string("rm -rf /")])
        check("a paired Mac can't call anything outside the allowlist", !refused.ok)
        if let bad = try? JSONCoding.encoder(pretty: false).encode(RemoteEnvelope(device: link.deviceID, token: RemotePairing.makeToken(), method: "remote.products")) {
            let response = RemoteServe.handle(bad) { model.handleRemoteEnvelope($0.params ?? [:]) }
            check("a wrong token is refused", !response.ok)
        }
        model.revokePairedMac(mac)
        let afterRevoke = await model.remoteCall("remote.products")
        check("a revoked Mac is refused", !afterRevoke.ok && afterRevoke.error?.contains("isn't paired") == true, afterRevoke.error ?? "")
        await model.unpairRemote()
        check("unpairing forgets the host and deletes the token", model.remoteHost == nil && (try? model.keychain.read(link.tokenLocator)) == nil)
    }

    /// A product's own agent and model, the restart after new skills, and the usage panel's use-it-before-it-resets note.
    private static func agentChoiceChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-agent-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = GenesisRequest(name: "Selftest Agent", idea: "", parent: root.path, folder: "selftest-agent", starter: GenesisStarter.find("empty"))
        let folder = root.appending(path: "selftest-agent")
        guard await model.createProject(request) == nil, let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
            return check("a product for the agent choice checks", false)
        }
        let global = model.portfolio.settings.aiAgentProgram
        check("a product follows the agent in Settings until it picks one", model.portfolio.agentProgram(for: product) == global)
        // A program that is not installed, so nothing real starts.
        model.setAgent("selftest-agent", for: product)
        model.setAgentModel("selftest-model", agent: "selftest-agent", for: product)
        var current = model.product(product.id) ?? product
        check("a product's own agent and model are saved", model.portfolio.agentProgram(for: current) == "selftest-agent"
              && model.portfolio.agentModel(for: current) == "selftest-model" && model.portfolio.settings.aiAgentProgram == global)
        model.openAgent(current)
        check("Open with starts the product's own agent", model.toast?.text.contains("selftest-agent is not installed") == true
              && model.terminals.sessions(for: product.id).isEmpty, model.toast?.text ?? "")
        model.openAgent(current, program: "selftest-other-agent", model: "selftest-other-model")
        check("Open With starts the agent picked for this one session", model.toast?.text.contains("selftest-other-agent is not installed") == true
              && model.portfolio.agentProgram(for: model.product(product.id)) == "selftest-agent", model.toast?.text ?? "")

        guard let launch = TerminalLaunch.command(["/bin/sleep", "30"], kind: .agent, title: "agent", in: folder.path) else {
            return check("a stand-in agent session starts", false)
        }
        let session = model.terminals.open(launch, productID: product.id, checkoutID: current.checkouts.first?.id)
        check("a session started after the last skill change needs no restart", model.staleAgentSessions(current).isEmpty)
        try? await Task.sleep(for: .milliseconds(20))
        model.skillsChanged()
        check("installing skills while the agent runs asks for a restart", model.staleAgentSessions(current).map(\.id) == [session.id])
        model.restartAgent(current)
        check("Restart Agent closes the old session and starts the product's agent again",
              !model.terminals.sessions.contains { $0.id == session.id } && model.staleAgentSessions(current).isEmpty
              && model.toast?.text.contains("selftest-agent is not installed") == true, model.toast?.text ?? "")

        model.setAgent(nil, for: current)
        current = model.product(product.id) ?? product
        check("a product can go back to the agent in Settings", current.agentProgram == nil && model.portfolio.agentProgram(for: current) == global)
        check("every agent in the usage panel starts as one line and opens on a click", {
            let tools = AIUsageReader.sample(now: .now)
            guard let grok = tools.first(where: { $0.tool == GrokLimitCheck.toolName }), model.usageExpanded.isEmpty else { return false }
            model.toggleUsageDetails(grok.tool)
            let opened = model.usageExpanded == [grok.tool]
            model.toggleUsageDetails(grok.tool)
            return opened && model.usageExpanded.isEmpty && grok.summary().left == 69 && tools.allSatisfy { !$0.summary().text.isEmpty }
        }())
        // No installer runs here: an agent that is already installed is only reported.
        if let here = AgentInstaller.all.first(where: { ExecutableLocator.find($0.program) != nil }) {
            let open = model.terminals.sessions.count
            model.installAgent(here.program)
            check("installing an agent that is here says where it is", model.toast?.text.contains("is installed at") == true
                  && model.installingAgents.isEmpty && model.terminals.sessions.count == open, model.toast?.text ?? "")
        }
        check("usage that resets within a day unused is flagged", AIUsageReader.sample(now: .now).contains { !$0.expiring().isEmpty })

        // forgedeck issue add queues a file; the app moves it into the list and deletes the file.
        if let queued = ProductIssues.make(from: "Selftest item from the command line\nwith notes") {
            _ = try? IssueInbox.add(queued, to: current, location: model.store.location)
            model.importIssueInbox()
            let saved = model.product(product.id)?.issues?.first
            check("an item added from the command line lands in the Issues list", saved?.id == queued.id && saved?.notes == "with notes"
                  && IssueInbox.pending(model.store.location).items.isEmpty, model.toast?.text ?? "")
            check("a toast says it came from the command line", model.toast?.text.contains("from the command line") == true, model.toast?.text ?? "")
        }

        // forgedeck plan add: an agent in a terminal plans a feature; the app adds it to Plans, ready to review.
        let terminalPlan = #"{"title": "Selftest plan from a terminal", "summary": "Two small steps.", "steps": [{"id": "1", "title": "First"}, {"id": "2", "title": "Second"}]}"#
        if case .success(let queued) = PlanInbox.make(json: Data(terminalPlan.utf8), brief: "plan this out", agent: "codex"),
           current.hasLocal, let checkout = model.checkout(for: current) {
            _ = try? PlanInbox.add(queued, to: current, location: model.store.location)
            model.importPlanInbox()
            let saved = model.plan(queued.id, in: product.id)
            let tasks = URL(fileURLWithPath: checkout.path).appending(path: PlanWorkspace.path(queued) + "/tasks/task-1.md")
            check("a plan an agent adds from a terminal lands in Plans, ready to review", saved?.phase == .ready && saved?.steps.count == 2
                  && saved?.request == "plan this out" && saved?.startedWith == "codex" && PlanInbox.pending(model.store.location).items.isEmpty,
                  model.toast?.text ?? "")
            check("its task files are written and a toast says where to review it",
                  FileManager.default.fileExists(atPath: tasks.path) && model.toast?.text.contains("Review it under Plans") == true, model.toast?.text ?? "")
        } else {
            check("a plan an agent adds from a terminal lands in Plans, ready to review", false, "no usable plan or no folder")
        }

        // GitHub issues of the product's repository show beside the list and can be added to it once.
        var repo = Repository()
        repo.provider = "github"
        repo.owner = "selftest"
        repo.name = "repo"
        model.update(product.id) { $0.repositories.append(repo) }
        var remote = RemoteSnapshot()
        var ghIssue = GitHubIssueSummary()
        ghIssue.number = 7
        ghIssue.title = "Selftest GitHub issue"
        ghIssue.url = "https://github.com/selftest/repo/issues/7"
        remote.issues = [ghIssue]
        model.cache.remotes[repo.id] = remote
        let withRepo = model.product(product.id) ?? product
        let found = ProductIssues.githubIssues(withRepo, cache: model.cache)
        check("open GitHub issues of the product's repository are listed", found.map(\.issue.number) == [7])
        if let item = found.first {
            let added = model.addGitHubIssue(item, to: withRepo)
            let again = model.addGitHubIssue(item, to: model.product(product.id) ?? withRepo)
            let now = model.product(product.id) ?? withRepo
            check("a GitHub issue is added to the list once, linked back", added?.githubNumber == 7 && again == nil
                  && now.issues?.first?.githubURL == ghIssue.url && ProductIssues.githubIssues(now, cache: model.cache).isEmpty)
        }

        // More than ten selected items go to one plan, and every one of them points at it.
        for n in 1...12 { _ = model.addIssue("Selftest bulk item \(n)", to: model.product(product.id) ?? product) }
        let many = Array((model.product(product.id)?.issues ?? []).filter { $0.title.hasPrefix("Selftest bulk item") })
        let bulk = model.beginPlan(FeaturePlans.request(for: many), issues: many, in: model.product(product.id) ?? product)
        let afterPlan = model.product(product.id) ?? product
        check("one plan covers all twelve selected items", many.count == 12 && bulk?.linkedIssueIDs.count == 12
              && many.allSatisfy { model.openPlan(for: $0, in: afterPlan)?.id == bulk?.id })

        // The agent goes ahead from the planning terminal (no Execute): its step reports still count.
        if let bulk {
            model.updatePlan(bulk.id, in: product.id) {
                $0.phase = .ready
                $0.steps = [.init(id: "1", title: "First half"), .init(id: "2", title: "Second half")]
            }
            let report = IssueReports.Report(entries: [], steps: [.init(plan: bulk.id.uuidString, step: "1")], written: .now.addingTimeInterval(1))
            model.applyPlanProgress([report], to: product.id)
            let progressed = model.plan(bulk.id, in: product.id)
            check("a step reported on a plan nobody pressed Execute on still ticks off", progressed?.phase == .executing && progressed?.progress.done == 1)
            // Mark Done by hand moves every item the plan covers to Done.
            if let progressed { model.setPlanDone(progressed, true, in: model.product(product.id) ?? product) }
            let closed = (model.product(product.id)?.issues ?? []).filter { bulk.linkedIssueIDs.contains($0.id) }
            check("marking a plan done moves all twelve of its items to Done", closed.count == 12 && closed.allSatisfy(\.isDone)
                  && model.plan(bulk.id, in: product.id)?.phase == .done)
        }
    }

    /// Memory: the person's items and the agent's file both land in the list, every session's prompt carries them, and delete works.
    /// An agent for a sidebar group, without starting the agent: graphs built for products that have none (graphify
    /// scripted), merged for the group, and GROUP.md scoping the session to the chosen products.
    private static func groupAgentChecks(model: AppModel) async {
        struct ScriptedGraphify: ProcessRunning {
            func run(_ request: ProcessRequest) async throws -> ProcessResult {
                let args = request.arguments
                let target: URL? = switch args.first {
                case "update": args.count > 1 ? GroupGraphs.graphFile(args[1]) : nil
                case "merge-graphs": args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
                default: nil
                }
                guard let target else { return ProcessResult(exitCode: 2, stdout: "") }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(#"{"nodes":[],"links":[]}"#.utf8).write(to: target)
                return ProcessResult(exitCode: 0, stdout: "")
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-group-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let group = "Selftest Group"
        var made: [Product] = []
        for name in ["Selftest Alpha", "Selftest Beta"] {
            let folder = root.appending(path: Slug.make(name))
            let request = GenesisRequest(name: name, idea: "", parent: root.path, folder: Slug.make(name), starter: GenesisStarter.find("empty"))
            guard await model.createProject(request) == nil, let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
                return check("products for the group agent checks", false)
            }
            model.update(product.id) { $0.group = group }
            made.append(model.product(product.id) ?? product)
        }
        defer {
            for product in made { model.remove(product) }
            try? FileManager.default.removeItem(at: model.contextLocation.groupFolder(group))
            model.groupGraphRunner = SystemProcessRunner()
            model.graphifyProgram = nil
        }
        model.groupGraphRunner = ScriptedGraphify()
        model.graphifyProgram = URL(fileURLWithPath: "/usr/bin/true")

        let before = model.groupMembers(group)
        check("a group's members are its products, each without a graph yet",
              before.map(\.product.name) == ["Selftest Alpha", "Selftest Beta"] && before.allSatisfy { $0.unavailable == nil && $0.graph == .missing })
        let failed = await model.updateGroupGraphs(group, members: before)
        let after = model.groupMembers(group)
        check("starting graphs every product that has none", failed.isEmpty && after.allSatisfy { $0.graph != .missing })
        let merged = await model.mergeGroupGraphs(group, members: after)
        check("the products' graphs are merged into the group's folder", merged == model.contextLocation.groupGraph(group)
              && merged.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        guard let bundle = try? GroupContext.write(group: group, members: [after[0]], cache: model.cache, location: model.contextLocation, mergedGraph: merged),
              let text = try? String(contentsOf: bundle.contextFile, encoding: .utf8) else {
            return check("GROUP.md is written", false)
        }
        check("GROUP.md scopes the session to the chosen products",
              text.contains("You work across 1 product of the \(group) group: Selftest Alpha") && !text.contains("# Selftest Beta")
              && bundle.readableFolders == [made[0].checkouts[0].path] && bundle.workingDirectory == model.contextLocation.groupFolder(group).path)
        check("no repository gets ForgeDeck's group files", !FileManager.default.fileExists(atPath: made[0].checkouts[0].path + "/GROUP.md"))
        model.openGroupAgent(group)
        check("Open Agent for Group opens the group's sheet", model.sheet?.id == SheetKind.groupAgent(group).id)
        model.sheet = nil
        check("the palette offers an agent for the group", model.paletteCommands(openSettings: {}).contains { $0.id == "group-agent-\(group)" })
    }

    private static func memoryChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-memory-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = GenesisRequest(name: "Selftest Memory", idea: "", parent: root.path, folder: "selftest-memory", starter: GenesisStarter.find("empty"))
        let folder = root.appending(path: "selftest-memory")
        guard await model.createProject(request) == nil, let product = model.products.first(where: { $0.checkouts.first?.path == folder.path }) else {
            return check("a product for the memory checks", false)
        }
        let added = model.addMemory("Run the tests with make test.", kind: .rule, to: product)
        let again = model.addMemory("run the tests with make test", kind: .note, to: product)
        check("a typed rule is saved once", added && !again && model.product(product.id)?.memory?.count == 1)
        let file = folder.appending(path: ProductMemory.relativePath)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{\"add\": [{\"kind\": \"note\", \"text\": \"Webhooks retry, so the handler must be idempotent.\"}]}".utf8).write(to: file)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let notes = model.product(product.id)?.memory ?? []
        let learned = notes.first { $0.kind == .note }
        check("the agent's file adds to the memory", notes.count == 2 && learned?.addedBy == model.portfolio.settings.aiAgentProgram,
              notes.map(\.text).joined(separator: " | "))
        check("the agent's file is emptied once read", ProductMemory.read(folder: folder.path)?.entries == [])
        check("a toast names what the agent added", model.toast?.text.contains("memory") == true, model.toast?.text ?? "")
        let current = model.product(product.id) ?? product
        let bundle = try? AgentContextBundle.write(for: current, portfolio: model.portfolio, cache: model.cache, location: model.contextLocation)
        let context = bundle.flatMap { try? String(contentsOf: $0.contextFile, encoding: .utf8) } ?? ""
        check("every session's prompt carries the browser-testing rules", bundle?.pointer.contains("one browser at a time") == true)
        check("every session's prompt and context file carry the memory", bundle?.pointer.contains("]: Run the tests with make test.") == true
              && bundle?.pointer.contains(ProductMemory.relativePath) == true && context.contains("]: Webhooks retry"))
        if let learned { model.deleteMemory(learned, from: current) }
        check("an item can be deleted", model.product(product.id)?.memory?.map(\.text) == ["Run the tests with make test."])

        // An agent tidies the list: its file merges two items into one, and the removed ones can be restored.
        _ = model.addMemory("Tests run with make test", kind: .note, to: current)
        let pair = model.product(product.id)?.memory ?? []
        let merge = "{\"remove\": [\(pair.map { "\"\(ProductMemory.shortID($0))\"" }.joined(separator: ", "))], \"add\": [{\"kind\": \"rule\", \"text\": \"Run the tests with make test, never swift test.\"}]}"
        try? Data(merge.utf8).write(to: file)
        await model.reloadAgentFiles(model.product(product.id) ?? product)
        let merged = model.product(product.id)?.memory ?? []
        check("the agent's file merges items into one", pair.count == 2 && merged.map(\.text) == ["Run the tests with make test, never swift test."],
              merged.map(\.text).joined(separator: " | "))
        check("items an agent removed can be restored", model.memoryRemoved[product.id]?.count == 2)
        if let first = model.memoryRemoved[product.id]?.first { model.restoreMemory(first, to: model.product(product.id) ?? product) }
        check("a restored item is back in the memory", model.product(product.id)?.memory?.count == 2 && model.memoryRemoved[product.id]?.count == 1)

        // `forgedeck memory remove` queues a change the app applies.
        let target = model.product(product.id)?.memory?.first
        if let target, let latest = model.product(product.id) {
            _ = try? MemoryInbox.add(ProductMemory.Change(remove: [ProductMemory.shortID(target)]), to: latest, location: model.store.location)
            model.importMemoryInbox()
        }
        check("a queued command line change is applied and its file deleted", model.product(product.id)?.memory?.count == 1
              && MemoryInbox.pending(model.store.location).items.isEmpty, model.toast?.text ?? "")
        let optimize = ProductMemory.optimizePrompt(model.product(product.id) ?? product)
        check("Optimize asks for every change in the memory file", optimize.contains(ProductMemory.relativePath) && optimize.contains("Merge"))

        // The MCP tab lists the servers a Claude Code session in this folder loads, from the agent's own config.
        let entries = model.mcpEntries
        model.mcpEntries = [MCPServerEntry(name: "selftest-here", client: .claudeCode, projectPath: folder.path, transport: .stdio, program: "npx"),
                            MCPServerEntry(name: "selftest-other", client: .claudeCode, projectPath: "/nowhere", transport: .stdio)]
        let servers = MCPEditor.servers(program: "claude", checkout: folder.path, entries: model.mcpEntries)
        check("the MCP tab shows this folder's servers and not other folders'", servers.map(\.entry.name) == ["selftest-here"] && servers.first?.scope == .folder)
        let refused = await model.addMCPServer(model.product(product.id) ?? product, name: "bad name", kind: .command, target: "npx x", scope: .folder)
        check("the MCP tab refuses a bad name before running anything", !refused && model.toast?.isError == true)
        model.mcpEntries = entries
    }

    private static func genesisChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-genesis-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let before = model.products.count

        var request = GenesisRequest(name: "Selftest Notes", idea: "A note app for the self-test.\nSecond line.", parent: root.path,
                                     folder: "selftest-notes", starter: GenesisStarter.find("empty"))
        let error = await model.createProject(request)
        let folder = root.appending(path: "selftest-notes")
        let product = model.products.first { $0.checkouts.first?.path == folder.path }
        check("New Project makes the folder, README, .gitignore, and Git", error == nil
              && ["README.md", ".gitignore", ".git"].allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }, error ?? "")
        check("the new project is a product with its brief", product?.genesis?.idea.hasPrefix("A note app") == true && product?.tagline == "A note app for the self-test."
              && product?.primaryCheckout?.isGitRepository == true && product?.environment(tier: .development) != nil)
        // Files added in the sheet are copied into the project for the agent, and kept out of Git.
        let picked = root.appending(path: "picked.md")
        try? Data("# Spec".utf8).write(to: picked)
        var attached = GenesisRequest(name: "Selftest Attached", idea: "With a spec.", parent: root.path, folder: "selftest-attached", starter: GenesisStarter.find("empty"))
        attached.attachments = [picked.path]
        let attachedError = await model.createProject(attached)
        let attachedFolder = root.appending(path: "selftest-attached")
        check("files added to a new project are copied into it", attachedError == nil
              && FileManager.default.fileExists(atPath: attachedFolder.appending(path: ProjectAttachments.relativeFolder + "/picked.md").path), attachedError ?? "")
        check("attached files are kept out of Git", (try? String(contentsOf: attachedFolder.appending(path: ".gitignore"), encoding: .utf8))?.contains(ProjectAttachments.gitignoreLine) == true)
        check("the original attached file stays where it was", FileManager.default.fileExists(atPath: picked.path))
        if let made = model.products.first(where: { $0.checkouts.first?.path == attachedFolder.path }) {
            check("the planning prompt names the attached files", GenesisPrompt.plan(made, folder: attachedFolder.path, tools: [], cli: "forgedeck").contains(".forgedeck/attachments/picked.md"))
        }

        check("a Roblox idea with the Unity kit picked is caught", StarterKit.find("unity-game")?.platformMismatch(in: "Wild Islands for Roblox")?.id == "roblox-game")

        let again = await model.createProject(request)
        check("creating into the same folder again is refused", again != nil && model.products.count == before + 2, again ?? "nil")
        request.folder = "a/b"
        check("a folder name with a slash is refused", await model.createProject(request) != nil)
        let busy = root.appending(path: "busy")
        try? FileManager.default.createDirectory(at: busy, withIntermediateDirectories: true)
        try? Data("keep".utf8).write(to: busy.appending(path: "notes.txt"))
        request.folder = "busy"
        check("a folder with files is refused unless chosen", await model.createProject(request) != nil && model.products.count == before + 2)
        request.useExistingFolder = true
        request.name = "Selftest Busy"
        check("setting up in an existing folder keeps its files", await model.createProject(request) == nil
              && (try? String(contentsOf: busy.appending(path: "notes.txt"), encoding: .utf8)) == "keep")

        // A real generator, from a fixed argument list, in a built-in terminal.
        if ExecutableLocator.find("swift") != nil {
            let swiftRequest = GenesisRequest(name: "Selftest Tool", idea: "", parent: root.path, folder: "selftest-tool", starter: GenesisStarter.find("swift"))
            let made = await model.createProject(swiftRequest)
            let tool = model.products.first { $0.checkouts.first?.path == root.appending(path: "selftest-tool").path }
            let finished = await wait(90) { tool.flatMap { model.product($0.id)?.genesis?.scaffoldExit } != nil }
            check("a starter's generator runs in a terminal and its commands are proposed", made == nil && finished
                  && model.product(tool!.id)?.genesis?.scaffoldExit == 0
                  && FileManager.default.fileExists(atPath: root.appending(path: "selftest-tool/Package.swift").path)
                  && FileManager.default.fileExists(atPath: root.appending(path: "selftest-tool/\(RunSetup.relativePath)").path),
                  "\(made ?? "") exit=\(tool.flatMap { model.product($0.id)?.genesis?.scaffoldExit }.map(String.init) ?? "nil")")
            for session in model.terminals.sessions where session.productID == tool?.id { model.terminals.close(session) }
        }

        // The agent's plan, approved here, without starting an agent.
        if var planned = product {
            model.update(planned.id) { $0.genesis?.usesAgent = true; $0.genesis?.starter = nil; $0.genesis?.phase = .planning }
            planned = model.product(planned.id)!
            let blueprint = Blueprint(summary: "Notes app.", stack: .init(name: "SwiftUI", why: "Native", parts: ["Swift", "SwiftUI"]),
                                      steps: [.init(title: "Generate", status: "pending")],
                                      production: .init(host: "App Store"),
                                      variables: [.init(name: "SYNC_TOKEN", why: "sync server", secret: true, environments: ["production"])])
            let encoder = JSONEncoder()
            try? FileManager.default.createDirectory(at: folder.appending(path: ".forgedeck"), withIntermediateDirectories: true)
            try? encoder.encode(blueprint).write(to: folder.appending(path: BlueprintCheck.relativePath))
            await model.reloadAgentFiles(planned)
            check("a written blueprint waits for review", model.genesisChecklist(planned).rows.first { $0.item == .plan }?.state == .needsYou)
            model.approveBlueprint(planned, stack: blueprint.stack, note: nil, addProduction: true, addVariables: true, startAgent: false)
            let approved = model.product(planned.id)!
            let variable = model.portfolio.variables.first { $0.key == "SYNC_TOKEN" && $0.scope.productID == planned.id }
            let buildPlan = approved.genesis?.buildPlan.flatMap { id in approved.plans?.first { $0.id == id } }
            check("approving makes a ForgeDeck plan for the build from the blueprint",
                  buildPlan?.phase == .planning && buildPlan?.request.contains("1. Generate") == true
                  && FileManager.default.fileExists(atPath: folder.appending(path: PlanWorkspace.path(buildPlan!) + "/brief.md").path)
                  && model.genesisChecklist(approved).rows.first { $0.item == .build }?.detail.contains("build plan") == true)
            check("approving keeps the choice and adds Production with no checks",
                  approved.genesis?.approvedStack == "SwiftUI" && approved.environment(tier: .production)?.probes.isEmpty == true
                  && model.genesisChecklist(approved).rows.first { $0.item == .plan }?.state == .done)
            check("planned variables are names without values", variable != nil && variable?.credential == nil && variable?.plainValue == nil
                  && variable?.allowedTiers == [.production])
            let brief = RepoBrief.make(approved, cache: model.cache, packs: nil, includePack: false, isPrimary: true)
            check("the agent's context carries the project brief", brief.contains("A note app for the self-test.") && brief.contains("Stack chosen: SwiftUI"))
            model.finishGenesis(approved)
            check("closing the checklist keeps the brief", model.product(planned.id)?.genesis?.phase == .finished)
        }

        for product in model.products where product.checkouts.contains(where: { $0.path.hasPrefix(root.path) }) { model.remove(product) }
        check("the self-test projects are removed", model.products.count == before)
    }

    /// SiteForge with a stand-in for its command line: a script that answers as `siteforge` does.
    private static func siteForgeChecks(model: AppModel) async {
        let root = FileManager.default.temporaryDirectory.appending(path: "forgedeck-selftest-siteforge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "shop")
        let script = root.appending(path: "siteforge")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let site = #"{"site_id":"shop","name":"Shop","url":"https://shop.localhost","status":"stopped","stack":"node","code_folder":"\#(folder.path)","linked":"\#(folder.path)","repo":""}"#
            try """
            #!/bin/sh
            case "$1" in
              sites) printf '[%s]' '\(site)' ;;
              link-folder) printf '{"ok":true,"site":%s,"message":"Made %s"}' '\(site)' "${3#name=}" ;;
              start) printf '{"ok":true,"message":"Started"}' ;;
              *) printf '{"sites":[{"db_password":"selftest-db-password"}]}' ;;
            esac
            """.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            return check("the SiteForge stand-in is written", false, String(describing: error))
        }
        let client = SiteForgeClient(executable: script)
        var product = Product(name: "Shop")
        var checkout = LocalCheckout()
        checkout.name = "shop"
        checkout.path = folder.path
        product.checkouts = [checkout]

        model.siteForgeInstalled = true
        model.siteForgeSites = []
        check("a product with a folder can be run in SiteForge", model.canRunInSiteForge(product))
        let made = (try? await client.link(folder: folder.path, name: product.name)) ?? SiteForge.Answer(ok: false, message: "threw")
        check("Run in SiteForge links the folder by name", made.ok && made.message == "Made Shop" && made.site?.linked == folder.path, made.message)
        model.siteForgeSites = ((try? await client.sites()) ?? nil) ?? []
        check("the product shows the site that runs its folder", model.siteForgeSite(for: product)?.id == "shop" && !model.canRunInSiteForge(product))
        let started = (try? await client.start("shop")) ?? SiteForge.Answer(ok: false, message: "threw")
        check("Start waits for SiteForge's answer", started.ok && started.message == "Started")
        // A SiteForge without `sites` prints its state with passwords: nothing of it is kept
        let state = (try? await SystemProcessRunner().run(ProcessRequest(executable: script, arguments: ["state"])))?.stdout ?? ""
        check("an older SiteForge's state is never read as sites", state.contains("db_password") && SiteForge.decodeSites(state) == nil
              && !SiteForge.decodeAnswer(state, exitCode: 0).message.contains("selftest-db-password"))
        model.siteForgeSites = []
        model.siteForgeInstalled = false
        check("without SiteForge nothing is offered", !model.canRunInSiteForge(product))
    }

    private static func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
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

/// The self-test's stand-in for SSH: hands stdin to the host side in the same app, as `forgedeck remote serve` would.
private struct RemoteLoopback: ProcessRunning {
    let model: AppModel
    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        // Packing and unpacking run for real; only SSH is replaced.
        guard request.executable.lastPathComponent == "ssh" else { return try await SystemProcessRunner().run(request) }
        if request.arguments.last == SSHProbeCommand.forgeDeckReceive.remote, let file = request.stdinFile {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let response = await ProjectTransfer.receive(handle, runner: SystemProcessRunner()) { ipc in
                await MainActor.run { model.dispatchIPC(ipc) }
            }
            return ProcessResult(exitCode: 0, stdout: (try? JSONCoding.encoder(pretty: false).encode(response)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        let input = request.stdin ?? Data()
        let body = await MainActor.run { () -> String in
            let response = RemoteServe.handle(input) { ipc in model.handleRemoteEnvelope(ipc.params ?? [:]) }
            return (try? JSONCoding.encoder(pretty: false).encode(response)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        return ProcessResult(exitCode: 0, stdout: body)
    }
}
