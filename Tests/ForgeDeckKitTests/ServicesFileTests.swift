import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct ServicesFileTests {
    @Test func theCommentedSamplesCostTheAgentNothing() {
        #expect(ServicesFile.visible(ServicesFile.globalTemplate) == "# Services")
        #expect(ServicesFile.visible(ServicesFile.projectTemplate(Product(name: "Acme"))) == "# Services for Acme")
        #expect(ServicesFile.visible("a\n<!-- hidden -->\n\n\n\nb\n<!-- never closed") == "a\n\nb")
        // A file of headings and comments only adds no section.
        let product = Product(name: "Acme")
        #expect(ServicesFile.contextSection(global: "<!-- x -->", project: nil, product: product) == nil)
        #expect(ServicesFile.contextSection(global: nil, project: nil, product: product) == nil)
        // Neither template ships a real key.
        #expect(!ServicesFile.looksLikeItHoldsASecret(ServicesFile.globalTemplate))
    }

    @Test func bothFilesGoUnderOneSectionWithTheirHeadingsDemoted() throws {
        var product = Product(name: "Acme")
        product.slug = "acme"
        let section = try #require(ServicesFile.contextSection(
            global: "# Services\n\n## ElevenLabs\n- Key: ELEVENLABS_API_KEY\n\n```\n# not a heading\n```",
            project: "## Hi3D\n- Rules: quote first", product: product))
        #expect(section.hasPrefix("## Services\n"))
        #expect(section.contains("### For every project\n\n#### Services\n\n#### ElevenLabs"))
        #expect(section.contains("```\n# not a heading\n```"), "code blocks are left alone")
        #expect(section.contains("### For Acme only (`.forgedeck/services.md`)\n\n#### Hi3D"))
        #expect(section.contains("secret run acme --"))
    }

    @Test func aPastedKeyIsCaughtAndMaskedInTheContext() throws {
        let pasted = "## Stripe\n- Key: sk_live_abcdefghijklmnop"
        #expect(ServicesFile.looksLikeItHoldsASecret(pasted))
        #expect(!ServicesFile.looksLikeItHoldsASecret("## Stripe\n- Key: STRIPE_SECRET_KEY"))
        #expect(!ServicesFile.looksLikeItHoldsASecret("<!-- sk_live_abcdefghijklmnop -->"), "comments never reach the agent")

        let root = FileManager.default.temporaryDirectory.appending(path: "services-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let location = ContextLocation(root: root.appending(path: "context"))
        try ServicesFile.save(pasted, to: location.servicesFile, privateFile: true)
        let mode = try FileManager.default.attributesOfItem(atPath: location.servicesFile.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let bundle = try AgentContextBundle.write(for: Product(name: "Acme"), portfolio: Portfolio(), cache: ObservationCache(), location: location)
        let context = try String(contentsOf: bundle.contextFile, encoding: .utf8)
        #expect(context.contains("#### Stripe") && !context.contains("sk_live_abcdefghijklmnop"))
    }

    @Test func everySessionSeesTheSharedAndTheProjectFile() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "services-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let code = root.appending(path: "code")
        var product = Product(name: "Islands")
        var checkout = LocalCheckout()
        checkout.name = "islands"
        checkout.path = code.path
        product.checkouts = [checkout]
        let location = ContextLocation(root: root.appending(path: "context"))
        #expect(location.servicesFile == root.appending(path: "services.md"))

        try ServicesFile.save("## ElevenLabs\n- Use for: voices", to: location.servicesFile, privateFile: true)
        try ServicesFile.save("## Suno\n- Use for: music", to: ServicesFile.productFile(checkoutPath: code.path), privateFile: false)
        #expect(FileManager.default.fileExists(atPath: code.appending(path: ".forgedeck/services.md").path))

        let bundle = try AgentContextBundle.write(for: product, portfolio: Portfolio(), cache: ObservationCache(), location: location)
        let context = try String(contentsOf: bundle.contextFile, encoding: .utf8)
        #expect(context.contains("## Services") && context.contains("#### ElevenLabs") && context.contains("#### Suno"))

        // A demo product gets none.
        var demo = product
        demo.isDemo = true
        let demoContext = try String(contentsOf: AgentContextBundle.write(for: demo, portfolio: Portfolio(), cache: ObservationCache(), location: location).contextFile, encoding: .utf8)
        #expect(!demoContext.contains("## Services"))
    }
}
