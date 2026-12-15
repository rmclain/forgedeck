import CommonCrypto
import CryptoKit
import Foundation

/// A keys file: the Keychain secrets of variables (like the Leads companion token) and connections, sealed with a
/// passphrase so they can move to another install of ForgeDeck or be kept as a backup.
///
/// The file holds a format tag, the key derivation settings, and one AES-GCM sealed box. Names, products, and values are
/// all inside the box: without the passphrase the file says only how many keys it holds. Values exist in memory only
/// while a file is sealed or opened; they are never written anywhere but the box and the Keychain.
public enum KeyBundle {
    public static let format = "forgedeck-keys"
    public static let fileExtension = "forgedeckkeys"
    public static let minimumPassphrase = 12
    /// PBKDF2-HMAC-SHA256 rounds: OWASP's 2023 figure for SHA-256.
    public static let defaultRounds = 600_000

    public struct Item: Codable, Sendable, Equatable {
        /// The variable, without a plain value. nil for a connection.
        public var variable: VariableDefinition?
        public var connection: Connection?
        /// The product the variable belongs to, by slug, so it lands on the same product in another install.
        public var productSlug: String?
        /// For an environment variable: the environment's tier, so it lands on the same tier there.
        public var environmentTier: EnvironmentTier?
        /// For a Shared secret: its products by slug, so it reaches the same products in another install.
        public var sharedWithSlugs: [String]?
        public var value: String

        public init(variable: VariableDefinition? = nil, connection: Connection? = nil, productSlug: String? = nil,
                    environmentTier: EnvironmentTier? = nil, value: String) {
            self.variable = variable
            self.connection = connection
            self.productSlug = productSlug
            self.environmentTier = environmentTier
            self.value = value
        }

        public var name: String {
            if let variable { return variable.key + (productSlug.map { " · \($0)" } ?? "") }
            return connection.map { "\($0.provider.rawValue) · \($0.displayName)" } ?? "?"
        }
    }

    struct Payload: Codable {
        var exportedAt: Date
        var items: [Item]
    }

    struct Envelope: Codable {
        var format: String
        var version: Int
        var kdf: String
        var rounds: Int
        var salt: String
        var sealed: String
        var count: Int
    }

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case notAKeysFile, newerVersion, wrongPassphrase, weakPassphrase(String), crypto

        public var description: String {
            switch self {
            case .notAKeysFile: "This is not a \(Brand.name) keys file."
            case .newerVersion: "This keys file was made by a newer \(Brand.name). Update to open it."
            case .wrongPassphrase: "Wrong passphrase, or the file was changed. Nothing was imported."
            case .weakPassphrase(let why): why
            case .crypto: "The keys could not be encrypted."
            }
        }
    }

    /// Why a passphrase is not good enough, or nil.
    public static func passphraseProblem(_ passphrase: String, confirm: String? = nil) -> String? {
        if passphrase.count < minimumPassphrase { return "Use at least \(minimumPassphrase) characters. A few unrelated words work well." }
        if Set(passphrase).count < 5 { return "Use more different characters." }
        if let confirm, confirm != passphrase { return "The two passphrases don't match." }
        return nil
    }

    // MARK: Sealing

    public static func seal(_ items: [Item], passphrase: String, rounds: Int = defaultRounds, now: Date = .now) throws -> Data {
        if let problem = passphraseProblem(passphrase) { throw Failure.weakPassphrase(problem) }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess, let key = derive(passphrase, salt: salt, rounds: rounds) else { throw Failure.crypto }
        let plain = try JSONCoding.encoder().encode(Payload(exportedAt: now, items: items))
        let header = Data("\(format)/1".utf8)
        guard let box = try? AES.GCM.seal(plain, using: key, authenticating: header), let combined = box.combined else { throw Failure.crypto }
        let envelope = Envelope(format: format, version: 1, kdf: "pbkdf2-sha256", rounds: rounds,
                                salt: salt.base64EncodedString(), sealed: combined.base64EncodedString(), count: items.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    /// How many keys a file holds, read without the passphrase. nil when it is not a keys file.
    public static func count(_ data: Data) -> Int? {
        (try? JSONDecoder().decode(Envelope.self, from: data)).flatMap { $0.format == format ? $0.count : nil }
    }

    public static func open(_ data: Data, passphrase: String) throws -> [Item] {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.format == format else { throw Failure.notAKeysFile }
        guard envelope.version <= 1 else { throw Failure.newerVersion }
        guard envelope.kdf == "pbkdf2-sha256", (10_000...10_000_000).contains(envelope.rounds),
              let salt = Data(base64Encoded: envelope.salt), let sealed = Data(base64Encoded: envelope.sealed) else { throw Failure.notAKeysFile }
        guard let key = derive(passphrase, salt: salt, rounds: envelope.rounds) else { throw Failure.crypto }
        let header = Data("\(format)/\(envelope.version)".utf8)
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key, authenticating: header) else { throw Failure.wrongPassphrase }
        guard let payload = try? JSONCoding.decoder().decode(Payload.self, from: plain) else { throw Failure.notAKeysFile }
        return payload.items
    }

    static func derive(_ passphrase: String, salt: Data, rounds: Int) -> SymmetricKey? {
        let password = Array(passphrase.utf8).map { CChar(bitPattern: $0) }
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count,
                                 saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count)
        }
        return status == kCCSuccess ? SymmetricKey(data: key) : nil
    }

    // MARK: What goes out

    /// The Keychain-backed secrets a keys file can carry. Demo products are left out. 1Password and environment
    /// references are not values: the configuration export already carries them.
    public static func exportable(_ portfolio: Portfolio) -> (variables: [VariableDefinition], connections: [Connection]) {
        let demo = Set(portfolio.products.filter(\.isDemo).map(\.id))
        let variables = portfolio.variables.filter { variable in
            variable.isSecret && variable.credential?.origin == .keychain && !(variable.scope.productID.map(demo.contains) ?? false)
        }
        let connections = portfolio.connections.filter { $0.credential?.origin == .keychain }
        return (variables, connections)
    }

    /// An item for a variable, with what it needs to land in the right place in another install.
    public static func item(_ variable: VariableDefinition, value: String, in portfolio: Portfolio) -> Item {
        var copy = variable
        copy.plainValue = nil
        let product = portfolio.product(id: variable.scope.productID)
        var tier: EnvironmentTier?
        if case .environment(_, let environment) = variable.scope { tier = product?.environments.first { $0.id == environment }?.tier }
        var item = Item(variable: copy, productSlug: product?.slug, environmentTier: tier, value: value)
        item.sharedWithSlugs = variable.sharedWith.map { ids in ids.compactMap { portfolio.product(id: $0)?.slug } }
        return item
    }

    // MARK: What comes in

    public enum Action: Sendable, Equatable {
        /// Write the value into this existing item's Keychain entry.
        case fill(CredentialReference)
        /// Add this variable (with a fresh Keychain entry) and write the value.
        case addVariable(VariableDefinition)
        case addConnection(Connection)
        /// Already has a value here and replacing was not asked for.
        case keep
        /// The product or environment it belongs to is not in this install.
        case noPlace(String)
    }

    /// Decides, for each item, where its value goes. `hasValue` says whether a Keychain entry already holds a value.
    public static func plan(_ items: [Item], into portfolio: Portfolio, replace: Bool,
                            hasValue: (CredentialReference) -> Bool) -> [(item: Item, action: Action)] {
        items.map { item in (item, action(for: item, in: portfolio, replace: replace, hasValue: hasValue)) }
    }

    static func action(for item: Item, in portfolio: Portfolio, replace: Bool, hasValue: (CredentialReference) -> Bool) -> Action {
        func fillOrKeep(_ credential: CredentialReference?) -> Action? {
            guard let credential, credential.origin == .keychain else { return nil }
            return !replace && hasValue(credential) ? .keep : .fill(credential)
        }
        if let connection = item.connection {
            let match = portfolio.connections.first { $0.id == connection.id }
                ?? portfolio.connections.first { $0.provider == connection.provider && $0.accountIdentity == connection.accountIdentity && !$0.accountIdentity.isEmpty }
            if let match {
                if let action = fillOrKeep(match.credential) { return action }
                return .noPlace("\(match.displayName) here keeps its key outside the Keychain")
            }
            var fresh = connection
            fresh.credential = .keychain()
            return .addConnection(fresh)
        }
        guard let variable = item.variable else { return .noPlace("empty entry") }
        guard let scope = scope(for: item, in: portfolio) else {
            return .noPlace(item.productSlug.map { "no product \($0) here" } ?? "its place is not in this install")
        }
        let match = portfolio.variables.first { $0.id == variable.id }
            ?? portfolio.variables.first { $0.key == variable.key && $0.scope == scope && $0.isSecret && ($0.sharedWith == nil) == (variable.sharedWith == nil) }
        if let match {
            if let action = fillOrKeep(match.credential) { return action }
            return .noPlace("\(match.key) here is not a Keychain secret")
        }
        var fresh = variable
        if let shared = variable.sharedWith {
            // The same ids when they exist here, else the products by slug.
            let here = shared.filter { portfolio.product(id: $0) != nil } + (item.sharedWithSlugs ?? []).compactMap { portfolio.product(slug: $0)?.id }
            var seen = Set<UUID>()
            let ids = here.filter { seen.insert($0).inserted }
            guard !ids.isEmpty else { return .noPlace("none of the products it is shared with are here") }
            fresh.sharedWith = ids
        }
        fresh.scope = scope
        fresh.plainValue = nil
        fresh.credential = .keychain()
        fresh.updatedAt = .now
        return .addVariable(fresh)
    }

    /// The variable's scope in this install: the same ids when they exist here, else the product by slug and the
    /// environment by tier.
    static func scope(for item: Item, in portfolio: Portfolio) -> VariableScope? {
        guard let variable = item.variable else { return nil }
        let product = portfolio.product(id: variable.scope.productID) ?? item.productSlug.flatMap(portfolio.product(slug:))
        switch variable.scope {
        case .global: return .global
        case .organization(let organization): return portfolio.organizations.contains(where: { $0.id == organization }) ? variable.scope : nil
        case .product: return product.map { .product($0.id) }
        case .component(_, let component):
            guard let product, product.components.contains(where: { $0.id == component }) else { return nil }
            return .component(product: product.id, component: component)
        case .environment(_, let environment):
            guard let product else { return nil }
            if product.environments.contains(where: { $0.id == environment }) { return .environment(product: product.id, environment: environment) }
            guard let tier = item.environmentTier, let match = product.environment(tier: tier) else { return nil }
            return .environment(product: product.id, environment: match.id)
        case .profile(_, let profile):
            guard let product, product.profiles.contains(where: { $0.id == profile }) else { return nil }
            return .profile(product: product.id, profile: profile)
        }
    }
}
