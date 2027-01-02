import ForgeDeckKit
import Foundation

// Everything an agent proposed that waits for the person's review, in one list: plans, a new project's blueprint, run
// setup (what Play runs), proposed environments (production included), and skills. The review banner, the sidebar's
// Waiting on you, and the product tabs read it, so "ready to review in ForgeDeck" always has an obvious place to go.

struct ReviewItem: Identifiable {
    enum Kind { case plan, blueprint, runSetup, environments, skills, groups }

    let id: String
    let kind: Kind
    let product: Product?
    /// What it is, in a few words: "Run setup", "Plan: Dark mode".
    let title: String
    /// One short line of detail.
    let detail: String
    /// The product tab that shows it, under the sheet.
    let tab: ProductTab?
    /// Production is involved: drawn in the production color.
    var isProduction = false
}

extension AppModel {
    /// Everything waiting for the person's review, plans first, then per product in sidebar order.
    var reviews: [ReviewItem] {
        var items: [ReviewItem] = []
        for (product, plan) in plansToReview {
            items.append(ReviewItem(id: "plan-\(plan.id)", kind: .plan, product: product, title: "Plan: \(plan.name)",
                                    detail: "\(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s")", tab: .plans))
        }
        for product in activeProducts {
            if product.genesis != nil, genesisChecklist(product).rows.contains(where: { $0.item == .plan && $0.state == .needsYou }) {
                items.append(ReviewItem(id: "blueprint-\(product.id)", kind: .blueprint, product: product, title: "Project blueprint",
                                        detail: "approve it to start building", tab: .overview))
            }
            let run = runProposals(product)
            if !run.isEmpty {
                items.append(ReviewItem(id: "run-\(product.id)", kind: .runSetup, product: product, title: "Run setup for Play",
                                        detail: "\(run.count) command\(run.count == 1 ? "" : "s") proposed", tab: .overview))
            }
            let environments = environmentProposals(product)
            if !environments.isEmpty {
                let production = environments.contains { $0.tier == .production }
                items.append(ReviewItem(id: "env-\(product.id)", kind: .environments, product: product,
                                        title: production ? "Production environment" : "Environments",
                                        detail: "\(environments.count) change\(environments.count == 1 ? "" : "s") proposed", tab: .overview,
                                        isProduction: production))
            }
            let skills = skillsToReview(product)
            if !skills.isEmpty {
                items.append(ReviewItem(id: "skills-\(product.id)", kind: .skills, product: product, title: "Skills",
                                        detail: "\(skills.count) suggested", tab: .development))
            }
        }
        if !groupProposals.isEmpty {
            items.append(ReviewItem(id: "groups", kind: .groups, product: nil, title: "Sidebar groups",
                                    detail: "\(groupProposals.count) suggested", tab: nil))
        }
        return items
    }

    /// How many reviews a product tab holds.
    func reviewCount(_ product: Product, tab: ProductTab) -> Int {
        let work: Set<ProductTab> = [.plans, .issues]
        return reviews.filter { item in
            guard item.product?.id == product.id, let itemTab = item.tab else { return false }
            return itemTab == tab || (work.contains(itemTab) && work.contains(tab))
        }.count
    }

    /// Opens a review: its product and tab underneath, its review sheet on top.
    func openReview(_ item: ReviewItem) {
        if let product = item.product {
            route = .product(product.id)
            if let tab = item.tab { productTab = tab }
        }
        switch item.kind {
        case .plan:
            if let product = item.product, let plan = plansToReview.first(where: { "plan-\($0.plan.id)" == item.id })?.plan {
                reviewPlan(plan, in: product)
            }
        case .blueprint: if let product = item.product { sheet = .blueprint(product.id) }
        case .runSetup: if let product = item.product { reviewRunSetup(product) }
        case .environments: if let product = item.product { sheet = .environmentProposals(product.id) }
        case .skills: break // The skills card on Development is the review.
        case .groups: sheet = .groupProposals
        }
    }
}

extension ReviewItem {
    /// Why this review keeps its product under Waiting on you.
    var waitReason: WaitReason? {
        switch kind {
        case .plan: .plan
        case .blueprint: .blueprint
        case .runSetup: .runSetup
        case .environments: isProduction ? .production : .environments
        case .skills: .skills
        case .groups: nil
        }
    }
}

extension WaitReason {
    /// The sidebar's icon for the reason.
    var icon: KitIcon {
        switch self {
        case .asks: .question
        case .blocked: .alert
        case .stopped: .error
        case .outOfUsage: .gauge
        case .idle: .clock
        case .yourTurn: .yourTurn
        case .check: .check
        case .plan: .checklist
        case .blueprint: .document
        case .production, .environments: .infra
        case .runSetup: .play
        case .skills: .sparkle
        }
    }

    var tone: Tone {
        switch self {
        case .asks, .blocked, .outOfUsage, .check: .warn
        case .stopped: .err
        case .production: .prod
        default: .accent
        }
    }
}

extension AppModel {
    /// Why each product waits on the person, most urgent first: its agents' states, then its reviews.
    func waitReasons(board: [AgentBoardRow], reviews: [ReviewItem]) -> [UUID: [WaitReason]] {
        var found: [UUID: [WaitReason]] = [:]
        for row in board {
            guard let id = row.productID, let reason = WaitReason.from(row.state, hasSuggestion: row.suggestion != nil) else { continue }
            found[id, default: []].append(reason)
        }
        for product in activeProducts where !product.isDemo {
            guard (product.plans ?? []).contains(where: { $0.phase == .executing && !$0.checkGroups.isEmpty }) else { continue }
            found[product.id, default: []].append(.check)
        }
        for item in reviews {
            guard let id = item.product?.id, let reason = item.waitReason else { continue }
            found[id, default: []].append(reason)
        }
        return found.mapValues { WaitReason.ordered($0) }
    }
}
