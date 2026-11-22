import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct IssueSelectionTests {
    func issues(_ count: Int, notes: Int = 50) -> [ProductIssue] {
        (1...count).map { ProductIssue(title: "Item \($0)", notes: String(repeating: "n", count: notes)) }
    }

    @Test func oneSessionTakesEverySelectedItem() {
        let product = Product(name: "App")
        let selected = issues(25)
        let prompt = ProductIssues.prompt(for: selected, product: product)
        #expect(prompt.contains("25 items"))
        #expect(selected.allSatisfy { prompt.contains("ID: \($0.id.uuidString)") })
        #expect(prompt.contains("25. \"Item 25\""))
    }

    @Test func longNotesAreShortenedSoTheWholeSelectionFits() {
        var product = Product(name: "App")
        product.slug = "app"
        let selected = issues(40, notes: 8_000)
        let prompt = ProductIssues.prompt(for: selected, product: product)
        #expect(prompt.count < ProductIssues.promptNotesBudget + 40 * 400 + 3_000)
        #expect(prompt.contains("forgedeck issue list app --json"))
        // A few items keep their notes whole.
        let few = ProductIssues.prompt(for: issues(3, notes: 2_000), product: product)
        #expect(!few.contains("shortened"))
    }

    @Test func onePlanCanCoverSeveralItems() throws {
        let product = Product(name: "App")
        let selected = issues(12)
        var plan = FeaturePlan(request: FeaturePlans.request(for: selected))
        plan.issueIDs = selected.map(\.id)
        #expect(plan.linkedIssueIDs == selected.map(\.id))
        let prompt = FeaturePlans.planPrompt(plan, issues: selected, product: product)
        #expect(prompt.contains("covers these 12 items") && selected.allSatisfy { prompt.contains($0.id.uuidString) })
        #expect(prompt.contains("Plan ID: \(plan.id.uuidString)"))

        // A plan made from one item, saved before plans could cover several, still links to it.
        let single = FeaturePlan(request: "x", issueID: selected[0].id)
        #expect(single.linkedIssueIDs == [selected[0].id])
        var json = try #require(JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(single)) as? [String: Any])
        json["issueIDs"] = nil
        let decoded = try JSONCoding.decoder().decode(FeaturePlan.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.linkedIssueIDs == [selected[0].id])
    }

    @Test func aGitHubItemPointsAtItsOwnRepository() {
        var product = Product(name: "App")
        var repo = Repository()
        repo.provider = "github"; repo.owner = "acme"; repo.name = "app"
        product.repositories = [repo]
        var issue = ProductIssue(title: "From the other repo")
        issue.githubNumber = 4
        issue.githubURL = "https://github.com/acme/api/issues/4"
        #expect(ProductIssues.prompt(for: [issue], product: product).contains("--repo acme/api"))
    }
}
