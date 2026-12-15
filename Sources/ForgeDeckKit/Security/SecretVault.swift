import Foundation

// The secrets vault as agents use it. Every value lives in the Keychain (or 1Password, or an environment
// variable). An agent can list a product's secrets by name, store a value it already has (from stdin, never
// a command line), and run a command with the product's secrets in its environment. It never sees a value:
// `forgedeck secret run` masks every delivered value in the command's output.
//
// A secret can hold several fields (AWS: AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY). Each field is its own
// VariableDefinition with the same `group`, so resolution, precedence, and tier rules stay per key.

public enum SecretVaultError: Error, CustomStringConvertible, Equatable {
    case invalidName(String)
    case noFields
    case tooManyFields(Int)
    case duplicateField(String)
    case badLine(Int)
    case noTiers
    case unknownTier(String)
    case productionMixed
    case exists(keys: [String], tiers: [String])
    case emptyValue(String)

    public var description: String {
        switch self {
        case .invalidName(let name): "\"\(name)\" is not a valid name. Use letters, digits, and underscores, starting with a letter."
        case .noFields: "Nothing to store: stdin was empty."
        case .tooManyFields(let count): "\(count) fields is more than one secret holds (\(SecretVault.maxFields) at most)."
        case .duplicateField(let key): "\(key) appears twice."
        case .badLine(let line): "Line \(line) is not NAME=value."
        case .noTiers: "Choose at least one environment."
        case .unknownTier(let name): "\"\(name)\" is not an environment. Use development, staging, production, or preview."
        case .productionMixed: "A production secret is stored on its own. Store it again with --env production for production only."
        case .exists(let keys, let tiers):
            "\(keys.joined(separator: ", ")) already exist\(keys.count == 1 ? "s" : "") for \(tiers.joined(separator: ", ")). Add --replace to change \(keys.count == 1 ? "it" : "them")."
        case .emptyValue(let key): "\(key) has an empty value."
        }
    }
}

public enum SecretVault {
    public static let maxFields = 50
    public static let maxBytes = 64 * 1024

    /// One field to store: its name and where its value now is.
    public struct Field: Sendable, Equatable {
        public var key: String
        public var reference: CredentialReference
        public init(key: String, reference: CredentialReference) { self.key = key; self.reference = reference }
    }

    /// A secret as people and agents see it: one name, one or more fields, never a value.
    public struct Entry: Sendable, Equatable, Codable {
        public var name: String
        public var keys: [String]
        public var scope: String
        public var environments: [String]
        public var storedIn: String
        public var note: String
    }

    /// `KEY=value` lines (a .env file): blank lines and `#` comments are skipped, `export ` is allowed, and one
    /// pair of matching quotes around a value is removed.
    public static func parseFields(_ text: String) throws -> [(key: String, value: String)] {
        var fields: [(key: String, value: String)] = []
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix("\r") { line.removeLast() }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "=") else { throw SecretVaultError.badLine(index + 1) }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            guard VariableResolver.isValidKey(key) else { throw SecretVaultError.invalidName(key) }
            guard !value.isEmpty else { throw SecretVaultError.emptyValue(key) }
            guard !fields.contains(where: { $0.key == key }) else { throw SecretVaultError.duplicateField(key) }
            fields.append((key, value))
        }
        guard !fields.isEmpty else { throw SecretVaultError.noFields }
        guard fields.count <= maxFields else { throw SecretVaultError.tooManyFields(fields.count) }
        return fields
    }

    /// One value from stdin: a single trailing newline (from `echo` or a file) is not part of it.
    public static func singleValue(_ text: String) -> String {
        // "\r\n" is one Character in Swift, so dropping one drops either ending whole.
        guard let last = text.last, last == "\n" || last == "\r\n" else { return text }
        return String(text.dropLast())
    }

    /// `development,staging` or `local`. Production may not be mixed with another environment.
    public static func tiers(_ text: String?) throws -> [EnvironmentTier] {
        let words = (text ?? "development").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        var tiers: [EnvironmentTier] = []
        for word in words {
            let tier: EnvironmentTier? = switch word {
            case "local", "dev", "development": .development
            case "stage", "staging": .staging
            case "prod", "production": .production
            case "preview": .preview
            default: nil
            }
            guard let tier else { throw SecretVaultError.unknownTier(word) }
            if !tiers.contains(tier) { tiers.append(tier) }
        }
        guard !tiers.isEmpty else { throw SecretVaultError.noTiers }
        if tiers.contains(.production), tiers.count > 1 { throw SecretVaultError.productionMixed }
        return EnvironmentTier.allCases.filter(tiers.contains)
    }

    /// Stores a secret for a product: one definition per field, at product scope, for these environments.
    /// A key that already exists at product scope for one of these environments is replaced only with `replace`;
    /// the definitions it replaces are returned so the caller deletes their Keychain items.
    public static func define(_ name: String, fields: [Field], product: Product, tiers: [EnvironmentTier], replace: Bool, note: String = "",
                              in variables: inout [VariableDefinition], now: Date = .now) throws -> (added: [VariableDefinition], removed: [VariableDefinition]) {
        guard VariableResolver.isValidKey(name) else { throw SecretVaultError.invalidName(name) }
        guard !fields.isEmpty else { throw SecretVaultError.noFields }
        guard fields.count <= maxFields else { throw SecretVaultError.tooManyFields(fields.count) }
        guard !tiers.isEmpty else { throw SecretVaultError.noTiers }
        if tiers.contains(.production), tiers.count > 1 { throw SecretVaultError.productionMixed }
        var seen = Set<String>()
        for field in fields {
            guard VariableResolver.isValidKey(field.key) else { throw SecretVaultError.invalidName(field.key) }
            guard seen.insert(field.key).inserted else { throw SecretVaultError.duplicateField(field.key) }
        }
        let scope = VariableScope.product(product.id)
        let keys = Set(fields.map(\.key))
        let clashing = variables.filter { $0.scope == scope && keys.contains($0.key) && !Set($0.allowedTiers).isDisjoint(with: tiers) }
        if !clashing.isEmpty, !replace {
            throw SecretVaultError.exists(keys: Array(Set(clashing.map(\.key))).sorted(),
                                          tiers: EnvironmentTier.allCases.filter { tier in tiers.contains(tier) && clashing.contains { $0.allowedTiers.contains(tier) } }.map(\.rawValue))
        }
        // A replaced definition keeps the environments it was not replaced in.
        var removed: [VariableDefinition] = []
        for old in clashing {
            guard let index = variables.firstIndex(where: { $0.id == old.id }) else { continue }
            let rest = old.allowedTiers.filter { !tiers.contains($0) }
            if rest.isEmpty {
                removed.append(variables.remove(at: index))
            } else {
                variables[index].allowedTiers = rest
                variables[index].updatedAt = now
            }
        }
        let group: String? = fields.count == 1 && fields[0].key == name ? nil : name
        let added = fields.map { field in
            var definition = VariableDefinition()
            definition.key = field.key
            definition.scope = scope
            definition.isSecret = true
            definition.credential = field.reference
            definition.allowedTiers = tiers
            definition.group = group
            definition.note = note
            definition.updatedAt = now
            return definition
        }
        variables += added
        // A removed definition still referenced by a kept one (a split secret) keeps its Keychain item.
        let kept = Set(variables.compactMap { $0.credential?.locator })
        return (added, removed.filter { !kept.contains($0.credential?.locator ?? "") })
    }

    /// The product's secrets as entries: its own, its environments', and those it inherits, grouped by `group`.
    public static func entries(_ variables: [VariableDefinition], product: Product) -> [Entry] {
        let mine = variables.filter { variable in
            guard variable.isShared(with: product.id) else { return false }
            return switch variable.scope {
            case .global: true
            case .organization(let id): product.organizationID == id
            default: variable.scope.productID == product.id
            }
        }
        var entries: [Entry] = []
        let grouped = Dictionary(grouping: mine) { "\($0.group ?? $0.key)|\($0.scope)|\($0.allowedTiers.map(\.rawValue).joined(separator: ","))" }
        for (_, definitions) in grouped {
            let first = definitions[0]
            let scopeName: String = if case .environment(_, let id) = first.scope, let environment = product.environment(id: id) {
                "\(first.scope.title) · \(environment.name)"
            } else if first.sharedWith != nil { "Shared" } else { first.scope.title }
            entries.append(Entry(name: first.group ?? first.key, keys: definitions.map(\.key).sorted(), scope: scopeName,
                                 environments: first.allowedTiers.map(\.rawValue),
                                 storedIn: first.isSecret ? (first.credential?.origin.title ?? "No credential") : "Settings file (plain)",
                                 note: first.note))
        }
        return entries.sorted { ($0.name, $0.environments.first ?? "") < ($1.name, $1.environments.first ?? "") }
    }

    /// The product's environment for this tier, or a stand-in when it has none (a value for Local still reaches
    /// a project with no environments set up).
    public static func environment(_ name: String, in product: Product) throws -> ProductEnvironment {
        if let environment = ExecService.environment(named: name, in: product) { return environment }
        guard let tier = try tiers(name).first else { throw SecretVaultError.unknownTier(name) }
        return product.environment(tier: tier) ?? ProductEnvironment(name: tier.title, tier: tier)
    }

    /// Text that would show a value: the value itself and its base64 form, which a program might print instead.
    public static func masks(for values: [String]) -> [String] {
        values.flatMap { value in [value, Data(value.utf8).base64EncodedString()] }
    }
}

/// `forgedeck secret run`: a command with every secret of one product allowed in one environment, without a
/// profile. The output is always masked.
public struct SecretRunRequest: Sendable {
    public var productSlug: String
    public var environmentName: String
    public var command: [String]
    public var workingDirectory: URL?
    public var actor: String

    public init(productSlug: String, environmentName: String = "development", command: [String], workingDirectory: URL? = nil, actor: String = "cli") {
        self.productSlug = productSlug
        self.environmentName = environmentName
        self.command = command
        self.workingDirectory = workingDirectory
        self.actor = actor
    }
}

extension ExecService {
    /// Every secret of the product delivered in the environment, read just before the run. Production asks for
    /// Touch ID or the password at this Mac. Throws without reading any secret when a rule fails.
    public func plan(_ request: SecretRunRequest, portfolio: Portfolio) async throws -> ExecPlan {
        func deny(_ denial: ExecDenial, product: Product? = nil) -> ExecDenial {
            audit.record(AuditEvent(actor: request.actor, action: "secret.run.denied", product: product?.slug ?? request.productSlug,
                                    environment: request.environmentName, detail: "reason=\(denial.auditCode)", outcome: "denied"))
            return denial
        }
        guard let product = portfolio.product(slug: request.productSlug) else { throw deny(.unknownProduct(request.productSlug)) }
        guard !product.isArchived else { throw deny(.archived(product.name), product: product) }
        guard !product.isDemo else { throw deny(.unknownProduct(request.productSlug), product: product) }
        guard let environment = try? SecretVault.environment(request.environmentName, in: product) else {
            throw deny(.unknownEnvironment(request.environmentName), product: product)
        }
        guard let program = request.command.first, !program.isEmpty else { throw deny(.executableNotFound(""), product: product) }
        let programName = (program as NSString).lastPathComponent
        let path = program.contains("/") && !program.hasPrefix("/")
            ? (request.workingDirectory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).appending(path: program).path
            : program
        guard let executable = ExecutableLocator.find(path, environment: baseEnvironment) else {
            throw deny(.executableNotFound(programName), product: product)
        }

        let granted = VariableResolver.resolve(portfolio.variables, context: ResolutionContext(product: product, environment: environment))
            .filter(\.state.delivers)
        let secretKeys = granted.filter(\.isSecret).map(\.key)
        if environment.tier.isProduction, !secretKeys.isEmpty, portfolio.settings.requireAuthForProductionSecrets {
            let reason = "give \(programName) the production secrets \(secretKeys.joined(separator: ", ")) for \(product.name)"
            guard await authorizer.confirm(reason: reason) else { throw deny(.authenticationFailed, product: product) }
        }
        var env = baseEnvironment
        var values: [String] = []
        for variable in granted {
            guard let definition = variable.winner else { continue }
            if definition.isSecret {
                guard let reference = definition.credential else {
                    throw deny(.secretUnavailable(key: variable.key, reason: "no credential is stored"), product: product)
                }
                do {
                    let value = try await credentials.value(for: reference)
                    env[variable.key] = value
                    values.append(value)
                } catch {
                    throw deny(.secretUnavailable(key: variable.key, reason: String(describing: error)), product: product)
                }
            } else {
                // A value from before every value moved to the Keychain: masked the same way.
                let value = definition.plainValue ?? ""
                env[variable.key] = value
                values.append(value)
            }
        }
        env["FORGEDECK_PRODUCT"] = product.slug
        env["FORGEDECK_ENVIRONMENT"] = environment.tier.rawValue
        audit.record(AuditEvent(actor: request.actor, action: "secret.run", product: product.slug, environment: environment.name,
                                detail: "program=\(programName) variables=\(granted.map(\.key).joined(separator: ","))"))
        return ExecPlan(executable: executable, arguments: Array(request.command.dropFirst()),
                        workingDirectory: request.workingDirectory, grantedKeys: granted.map(\.key), secretKeys: secretKeys,
                        environment: env, secretValues: SecretVault.masks(for: values), product: product,
                        environmentName: environment.name, isProduction: environment.tier.isProduction)
    }
}
