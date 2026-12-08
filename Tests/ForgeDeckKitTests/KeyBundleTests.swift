import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct KeyBundleTests {
    let passphrase = "copper lantern orbit seven"

    func secret(_ key: String, scope: VariableScope) -> VariableDefinition {
        var variable = VariableDefinition()
        variable.key = key
        variable.scope = scope
        variable.isSecret = true
        variable.credential = .keychain()
        return variable
    }

    func portfolio() -> (Portfolio, Product) {
        var portfolio = Portfolio()
        var product = Product(name: "Shop")
        product.slug = "shop"
        var production = ProductEnvironment()
        production.tier = .production
        product.environments = [production]
        portfolio.products = [product]
        return (portfolio, product)
    }

    @Test func sealedKeysOpenOnlyWithThePassphrase() throws {
        let item = KeyBundle.Item(variable: secret("FORGEDECK_TOKEN", scope: .global), value: "tok_live_9f8e7d6c5b4a")
        let data = try KeyBundle.seal([item], passphrase: passphrase, rounds: 20_000)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("tok_live"), "the value is sealed")
        #expect(!text.contains("FORGEDECK_TOKEN"), "names are sealed too")
        #expect(KeyBundle.count(data) == 1)
        let opened = try KeyBundle.open(data, passphrase: passphrase)
        #expect(opened.map(\.value) == ["tok_live_9f8e7d6c5b4a"])
        #expect(opened.first?.variable?.id == item.variable?.id && opened.first?.variable?.key == "FORGEDECK_TOKEN")
        #expect(throws: KeyBundle.Failure.wrongPassphrase) { try KeyBundle.open(data, passphrase: passphrase + "x") }
        // A changed byte in the sealed box is caught, not decoded into something else.
        var envelope = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var sealed = Data(base64Encoded: envelope["sealed"] as! String)!
        sealed[sealed.count - 1] ^= 0x01
        envelope["sealed"] = sealed.base64EncodedString()
        let tampered = try JSONSerialization.data(withJSONObject: envelope)
        #expect(throws: KeyBundle.Failure.wrongPassphrase) { try KeyBundle.open(tampered, passphrase: passphrase) }
        #expect(throws: KeyBundle.Failure.notAKeysFile) { try KeyBundle.open(Data("{}".utf8), passphrase: passphrase) }
    }

    @Test func aWeakPassphraseIsRefused() {
        #expect(KeyBundle.passphraseProblem("short") != nil)
        #expect(KeyBundle.passphraseProblem("aaaaaaaaaaaaaaaa") != nil)
        #expect(KeyBundle.passphraseProblem(passphrase, confirm: passphrase + " ") != nil)
        #expect(KeyBundle.passphraseProblem(passphrase, confirm: passphrase) == nil)
        #expect(throws: KeyBundle.Failure.self) { try KeyBundle.seal([], passphrase: "short") }
    }

    @Test func onlyKeychainSecretsOfRealProductsGoOut() {
        var (portfolio, product) = portfolio()
        var demo = Product(name: "Demo")
        demo.isDemo = true
        portfolio.products.append(demo)
        var plain = VariableDefinition()
        plain.key = "LOG_LEVEL"
        plain.plainValue = "debug"
        var onePassword = secret("OP", scope: .global)
        onePassword.credential?.origin = .onePassword
        portfolio.variables = [secret("TOKEN", scope: .product(product.id)), secret("DEMO", scope: .product(demo.id)), plain, onePassword]
        #expect(KeyBundle.exportable(portfolio).variables.map(\.key) == ["TOKEN"])
    }

    @Test func importFillsMatchesAddsMissingAndKeepsWhatIsSet() {
        // The install the keys come from.
        var (source, sourceProduct) = portfolio()
        let token = secret("FORGEDECK_TOKEN", scope: .environment(product: sourceProduct.id, environment: sourceProduct.environments[0].id))
        source.variables = [token]
        let item = KeyBundle.item(token, value: "secret-value", in: source)
        #expect(item.productSlug == "shop" && item.environmentTier == .production)

        // Another install: the same product by slug, different ids, no such variable yet.
        var (target, targetProduct) = portfolio()
        targetProduct.id = UUID()
        target.products = [targetProduct]
        let added = KeyBundle.plan([item], into: target, replace: false) { _ in false }
        guard case .addVariable(let fresh) = added.first?.action else { Issue.record("expected a new variable"); return }
        #expect(fresh.scope == .environment(product: targetProduct.id, environment: targetProduct.environments[0].id))
        #expect(fresh.credential?.locator != token.credential?.locator, "a fresh Keychain entry")

        // The variable exists there: fill it, unless it already has a value and replacing was not asked for.
        target.variables = [fresh]
        #expect(KeyBundle.plan([item], into: target, replace: false) { _ in false }.first?.action == .fill(fresh.credential!))
        #expect(KeyBundle.plan([item], into: target, replace: false) { _ in true }.first?.action == .keep)
        #expect(KeyBundle.plan([item], into: target, replace: true) { _ in true }.first?.action == .fill(fresh.credential!))

        // No such product there.
        target.products = []
        guard case .noPlace = KeyBundle.plan([item], into: target, replace: false, hasValue: { _ in false }).first?.action else {
            Issue.record("expected no place"); return
        }
    }
}
