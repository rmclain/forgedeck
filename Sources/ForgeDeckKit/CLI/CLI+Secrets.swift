import Foundation

// `forgedeck secret`: the vault for agents. list shows names, put stores a value from stdin, run starts a
// command with the product's secrets and masks them in its output. No command prints a value.

extension CLI {
    func secret(_ args: Arguments) async -> Int32 {
        var args = args
        let sub = args.positional.isEmpty ? "" : args.positional.removeFirst()
        switch sub {
        case "list": return secretList(args)
        case "put": return secretPut(args)
        case "run": return await secretRun(args)
        default:
            io.err(Self.secretUsage)
            return CLIExit.usage
        }
    }

    static let secretUsage = """
    usage: \(Brand.cliName) secret list <product> [--env <environment>] [--json]
           \(Brand.cliName) secret put <product> <NAME> [--env development|staging|production|preview[,…]] [--fields] [--replace] [--note <text>]  < value
           \(Brand.cliName) secret run <product> [--env <environment>] -- <program> [args...]
    """

    // MARK: list

    private func secretList(_ args: Arguments) -> Int32 {
        guard let portfolio = loadPortfolio(), let product = product(args.positional.first, in: portfolio) else { return CLIExit.failure }
        var entries = SecretVault.entries(portfolio.variables, product: product)
        if let wanted = args.flags["env"] {
            guard let environment = try? SecretVault.environment(wanted, in: product) else {
                io.err("error: \(SecretVaultError.unknownTier(wanted))")
                return CLIExit.usage
            }
            let delivered = Set(VariableResolver.resolve(portfolio.variables, context: ResolutionContext(product: product, environment: environment))
                .filter(\.state.delivers).map(\.key))
            entries = entries.filter { entry in entry.environments.contains(environment.tier.rawValue) && entry.keys.contains { delivered.contains($0) } }
        }
        if args.switches.contains("json") {
            io.out(json(entries))
            return CLIExit.ok
        }
        guard !entries.isEmpty else {
            io.out("\(product.name) has no secrets\(args.flags["env"].map { " for \($0)" } ?? ""). Add one: \(Brand.cliName) secret put \(product.slug) NAME < value")
            return CLIExit.ok
        }
        for entry in entries {
            let fields = entry.keys == [entry.name] ? "" : " (" + entry.keys.joined(separator: ", ") + ")"
            io.out("\(entry.name)\(fields) · \(entry.environments.joined(separator: ", ")) · \(entry.scope) · \(entry.storedIn)\(entry.note.isEmpty ? "" : " · " + entry.note)")
        }
        io.out("Values are never shown. Run a command with them: \(Brand.cliName) secret run \(product.slug) [--env <environment>] -- <program> ...")
        return CLIExit.ok
    }

    // MARK: put

    /// Reads the value from stdin (never an argument), writes it to the Keychain, and asks the app to add the
    /// definition. The app is the only writer of portfolio.json; it gets names and Keychain locators, no value.
    private func secretPut(_ args: Arguments) -> Int32 {
        guard args.positional.count >= 2 else {
            io.err(Self.secretUsage)
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio(), let product = product(args.positional[0], in: portfolio) else { return CLIExit.failure }
        guard !product.isDemo else {
            io.err("error: \(product.name) is a demo product. Its secrets are not kept.")
            return CLIExit.failure
        }
        let name = args.positional[1]
        let fields: [(key: String, value: String)]
        do {
            guard VariableResolver.isValidKey(name) else { throw SecretVaultError.invalidName(name) }
            _ = try SecretVault.tiers(args.flags["env"])
            let input = readSecretInput(prompt: args.switches.contains("fields") ? nil : "Value for \(name) (hidden): ")
            guard let input, !input.isEmpty else { throw SecretVaultError.noFields }
            if args.switches.contains("fields") {
                fields = try SecretVault.parseFields(input)
            } else {
                let value = SecretVault.singleValue(input)
                guard !value.isEmpty else { throw SecretVaultError.emptyValue(name) }
                fields = [(name, value)]
            }
        } catch {
            io.err("error: \(error)")
            return CLIExit.usage
        }
        let keychain = exec.credentials.keychain
        var written: [(key: String, reference: CredentialReference)] = []
        func undo() { for item in written { try? keychain.delete(item.reference.locator) } }
        for field in fields {
            let reference = CredentialReference.keychain()
            do { try keychain.write(field.value, locator: reference.locator) } catch {
                undo()
                io.err("error: the Keychain refused \(field.key): \(error)")
                return CLIExit.failure
            }
            written.append((field.key, reference))
        }
        var params: [String: JSONValue] = [
            "product": .string(product.slug), "name": .string(name), "env": .string(args.flags["env"] ?? "development"),
            "replace": .bool(args.switches.contains("replace")),
            "fields": .array(written.map { .object(["key": .string($0.key), "locator": .string($0.reference.locator), "id": .string($0.reference.id.uuidString)]) }),
        ]
        if let note = args.flags["note"] { params["note"] = .string(note) }
        switch RemoteIPC.send(IPCRequest(method: "secret.define", params: params, source: "cli"), location: store.location) {
        case .success(let response) where response.ok:
            io.out(response.message ?? "Saved \(name).")
            return CLIExit.ok
        case .success(let response):
            undo()
            io.err("error: \(response.error ?? "not saved")")
            return CLIExit.failure
        case .failure(let why):
            undo()
            io.err("error: \(why.message) \(Brand.name) must be open to store a secret.")
            return CLIExit.failure
        }
    }

    /// Everything on stdin when it is piped; at a terminal, one line typed without echo.
    private func readSecretInput(prompt: String?) -> String? {
        if isatty(STDIN_FILENO) != 0 {
            guard let prompt else { return nil }
            var buffer = [CChar](repeating: 0, count: 4096)
            guard let line = readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) else { return nil }
            defer { buffer.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress, 0, $0.count) } }
            return String(cString: line)
        }
        let data = FileHandle.standardInput.readData(ofLength: SecretVault.maxBytes + 1)
        guard data.count <= SecretVault.maxBytes else {
            io.err("error: more than \(SecretVault.maxBytes / 1024) KB on stdin.")
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: run

    private func secretRun(_ args: Arguments) async -> Int32 {
        guard let slug = args.positional.first, !args.rest.isEmpty else {
            io.err(Self.secretUsage)
            return CLIExit.usage
        }
        guard let portfolio = loadPortfolio() else { return CLIExit.failure }
        let slugMatch = product(slug, in: portfolio)?.slug ?? slug
        let plan: ExecPlan
        do {
            plan = try await exec.plan(SecretRunRequest(productSlug: slugMatch, environmentName: args.flags["env"] ?? "development", command: args.rest,
                                                        workingDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)),
                                       portfolio: portfolio)
        } catch let denial as ExecDenial {
            io.err("denied: \(denial)")
            return CLIExit.denied
        } catch {
            io.err("error: \(error)")
            return CLIExit.failure
        }
        io.err("\(Brand.cliName): \(plan.executable.lastPathComponent) receives \(plan.grantedKeys.isEmpty ? "no secrets" : plan.grantedKeys.joined(separator: ", ")) (\(plan.environmentName)); values are masked in its output")
        // Always masked: the output may reach an agent's chat.
        let code = await spawn(plan, true)
        exec.audit.record(AuditEvent(actor: "cli", action: "secret.run.finished", product: plan.product.slug, environment: plan.environmentName,
                                     detail: "program=\(plan.executable.lastPathComponent) exit=\(code)", outcome: code == 0 ? "ok" : "failed"))
        return code
    }
}
