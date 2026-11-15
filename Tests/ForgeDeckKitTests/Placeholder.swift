import Testing
@testable import ForgeDeckKit

@Test func slugsAreStable() {
    #expect(Slug.make("Orbit CRM") == "orbit-crm")
    #expect(Slug.unique("Lumen", taken: ["lumen"]) == "lumen-2")
}
