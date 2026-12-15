import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct SecretVaultTests {
    @Test func fieldsAreReadFromEnvLines() throws {
        let fields = try SecretVault.parseFields("""
        # AWS
        export AWS_ACCESS_KEY_ID=AKIAEXAMPLE

        AWS_SECRET_ACCESS_KEY="wJalr XUtnFEMI"
        REGION='us-east-1'
        """)
        #expect(fields.map(\.key) == ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "REGION"])
        #expect(fields.map(\.value) == ["AKIAEXAMPLE", "wJalr XUtnFEMI", "us-east-1"])
        #expect(throws: SecretVaultError.badLine(1)) { try SecretVault.parseFields("no equals sign") }
        #expect(throws: SecretVaultError.duplicateField("A")) { try SecretVault.parseFields("A=1\nA=2") }
        #expect(throws: SecretVaultError.invalidName("1BAD")) { try SecretVault.parseFields("1BAD=x") }
        #expect(throws: SecretVaultError.emptyValue("A")) { try SecretVault.parseFields("A=") }
        #expect(throws: SecretVaultError.noFields) { try SecretVault.parseFields("\n# nothing\n") }
    }

    @Test func aPipedValueLosesOnlyItsLastNewline() {
        #expect(SecretVault.singleValue("token\n") == "token")
        #expect(SecretVault.singleValue("token\r\n") == "token")
        #expect(SecretVault.singleValue("line1\nline2\n") == "line1\nline2")
    }

    @Test func productionIsStoredOnItsOwn() throws {
        #expect(try SecretVault.tiers(nil) == [.development])
        #expect(try SecretVault.tiers("staging, local") == [.development, .staging])
        #expect(try SecretVault.tiers("prod") == [.production])
        #expect(throws: SecretVaultError.productionMixed) { try SecretVault.tiers("development,production") }
        #expect(throws: SecretVaultError.unknownTier("moon")) { try SecretVault.tiers("moon") }
    }

    @Test func aSecretWithFieldsIsOneGroupAndAnExistingNameNeedsReplace() throws {
        let product = Product(name: "Shop")
        var variables: [VariableDefinition] = []
        let fields = ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"].map { SecretVault.Field(key: $0, reference: .keychain()) }
        let first = try SecretVault.define("AWS", fields: fields, product: product, tiers: [.development], replace: false, in: &variables)
        #expect(first.added.count == 2 && first.removed.isEmpty)
        #expect(variables.allSatisfy { $0.group == "AWS" && $0.isSecret && $0.scope == .product(product.id) && $0.allowedTiers == [.development] })
        // One value named after itself has no group.
        _ = try SecretVault.define("STRIPE_KEY", fields: [.init(key: "STRIPE_KEY", reference: .keychain())], product: product,
                                   tiers: [.development], replace: false, in: &variables)
        #expect(variables.first { $0.key == "STRIPE_KEY" }?.group == nil)

        let again = [SecretVault.Field(key: "AWS_ACCESS_KEY_ID", reference: .keychain())]
        #expect(throws: SecretVaultError.exists(keys: ["AWS_ACCESS_KEY_ID"], tiers: ["development"])) {
            try SecretVault.define("AWS", fields: again, product: product, tiers: [.development], replace: false, in: &variables)
        }
        let replaced = try SecretVault.define("AWS", fields: again, product: product, tiers: [.development], replace: true, in: &variables)
        #expect(replaced.removed.map(\.key) == ["AWS_ACCESS_KEY_ID"])
        #expect(variables.filter { $0.key == "AWS_ACCESS_KEY_ID" }.count == 1)
        // A production copy is its own secret: storing one leaves development alone.
        _ = try SecretVault.define("STRIPE_KEY", fields: [.init(key: "STRIPE_KEY", reference: .keychain())], product: product,
                                   tiers: [.production], replace: false, in: &variables)
        #expect(variables.filter { $0.key == "STRIPE_KEY" }.map(\.allowedTiers) == [[.development], [.production]])
    }

    @Test func replacingOneEnvironmentKeepsTheOthers() throws {
        let product = Product(name: "Shop")
        var variables: [VariableDefinition] = []
        _ = try SecretVault.define("TOKEN", fields: [.init(key: "TOKEN", reference: .keychain())], product: product,
                                   tiers: [.development, .staging], replace: false, in: &variables)
        let result = try SecretVault.define("TOKEN", fields: [.init(key: "TOKEN", reference: .keychain())], product: product,
                                            tiers: [.staging], replace: true, in: &variables)
        // The old definition keeps development and its Keychain item; nothing is deleted.
        #expect(result.removed.isEmpty)
        #expect(variables.map(\.allowedTiers).sorted { $0[0].rawValue < $1[0].rawValue } == [[.development], [.staging]])
    }

    @Test func entriesShowNamesFieldsAndNoValues() throws {
        let world = SecretWorld()
        var variables = world.portfolio.variables
        _ = try SecretVault.define("AWS", fields: ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"].map { .init(key: $0, reference: .keychain()) },
                                   product: world.product, tiers: [.development], replace: false, in: &variables)
        let entries = SecretVault.entries(variables, product: world.product)
        let aws = try #require(entries.first { $0.name == "AWS" })
        #expect(aws.keys == ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"])
        #expect(entries.contains { $0.name == "API_TOKEN" && $0.environments == ["production"] && $0.scope.contains("Production") })
        let text = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        for marker in SecretWorld.allSecretMarkers + [SecretWorld.plainMarker] { #expect(!text.contains(marker)) }
    }

    @Test func aRunGetsEveryDeliveredSecretWithoutAProfileAndMasksThem() async throws {
        let world = SecretWorld()
        let audit = MemoryAuditSink()
        let plan = try await world.exec(audit: audit).plan(SecretRunRequest(productSlug: world.product.slug, command: ["env"]), portfolio: world.portfolio)
        #expect(plan.grantedKeys == ["API_TOKEN", "FEATURE_FLAG"])
        #expect(plan.environment["API_TOKEN"] == SecretWorld.devMarker)
        #expect(plan.environment["PROD_ONLY_KEY"] == nil)
        // Every delivered value, plain ones too, and their base64 forms are masked in the output.
        #expect(plan.secretValues.contains(SecretWorld.devMarker) && plan.secretValues.contains(SecretWorld.plainMarker))
        #expect(plan.secretValues.contains(Data(SecretWorld.devMarker.utf8).base64EncodedString()))
        #expect(audit.events.map(\.action) == ["secret.run"])
        #expect(!audit.events.description.contains(SecretWorld.devMarker))
    }

    @Test func productionAsksAndNothingIsReadWhenRefused() async throws {
        let world = SecretWorld()
        let request = SecretRunRequest(productSlug: world.product.slug, environmentName: "production", command: ["env"])
        await #expect(throws: ExecDenial.authenticationFailed) { try await world.exec(authorizer: FixedAuthorizer(false)).plan(request, portfolio: world.portfolio) }
        #expect(world.secrets.reads == 0)
        let plan = try await world.exec(authorizer: FixedAuthorizer(true)).plan(request, portfolio: world.portfolio)
        #expect(plan.environment["API_TOKEN"] == SecretWorld.prodMarker && plan.environment["PROD_ONLY_KEY"] == SecretWorld.prodOnlyMarker)
        #expect(plan.isProduction)
    }

    @Test func archivedAndMissingProgramsAreDenied() async throws {
        let world = SecretWorld()
        await #expect(throws: ExecDenial.archived("Old Thing")) {
            try await world.exec().plan(SecretRunRequest(productSlug: "old-thing", command: ["env"]), portfolio: world.portfolio)
        }
        await #expect(throws: ExecDenial.executableNotFound("no-such-program-xyz")) {
            try await world.exec().plan(SecretRunRequest(productSlug: world.product.slug, command: ["no-such-program-xyz"]), portfolio: world.portfolio)
        }
        #expect(world.secrets.reads == 0)
    }
}

@Suite struct SharedSecretTests {
    @Test func aSharedSecretReachesOnlyTheProductsChosenAndAProductsOwnValueWins() throws {
        let world = SecretWorld()
        let other = world.portfolio.products[1]
        var vercel = VariableDefinition()
        vercel.key = "VERCEL_TOKEN"
        vercel.isSecret = true
        vercel.credential = .keychain()
        vercel.scope = .global
        vercel.sharedWith = [world.product.id]
        var portfolio = world.portfolio
        portfolio.variables.append(vercel)
        func delivered(_ product: Product) -> [String] {
            let environment = product.environment(tier: .development) ?? ProductEnvironment(name: "Local", tier: .development)
            return VariableResolver.resolve(portfolio.variables, context: ResolutionContext(product: product, environment: environment))
                .filter(\.state.delivers).map(\.key)
        }
        #expect(delivered(world.product).contains("VERCEL_TOKEN"))
        #expect(!delivered(other).contains("VERCEL_TOKEN"))
        #expect(SecretVault.entries(portfolio.variables, product: world.product).contains { $0.name == "VERCEL_TOKEN" && $0.scope == "Shared" })
        #expect(!SecretVault.entries(portfolio.variables, product: other).contains { $0.name == "VERCEL_TOKEN" })
        // The product's own value replaces the shared one.
        var own = vercel
        own.id = UUID()
        own.scope = .product(world.product.id)
        own.sharedWith = nil
        portfolio.variables.append(own)
        let resolved = VariableResolver.resolve(portfolio.variables, context: ResolutionContext(product: world.product, environment: world.local))
        #expect(resolved.first { $0.key == "VERCEL_TOKEN" }?.winner?.id == own.id)
        // Two shared tokens of one name for different products are not duplicates.
        var second = vercel
        second.id = UUID()
        second.sharedWith = [other.id]
        #expect(VariableResolver.duplicates([vercel, second]).isEmpty)
    }
}
