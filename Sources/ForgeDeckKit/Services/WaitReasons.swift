import Foundation

// Why a product sits under Waiting on you, in words first. The sidebar draws the most urgent reason as an icon and
// lists every reason in its tooltip, so the person knows what to do before opening the product.

public enum WaitReason: String, CaseIterable, Sendable, Hashable {
    /// An agent asked a question at its prompt.
    case asks
    /// An agent's checkpoint says only the person can go on.
    case blocked
    /// An agent's process ended without a report.
    case stopped
    /// An agent ran out of usage and the overseer suggests a switch or a wait.
    case outOfUsage
    /// A plan task's agent is idle at its prompt without a checkpoint.
    case idle
    /// An agent outside a plan finished its turn.
    case yourTurn
    /// Finished tasks wait for a check only the person can do.
    case check
    /// A plan is ready to review.
    case plan
    /// A new project's blueprint waits for approval.
    case blueprint
    /// A proposed production environment.
    case production
    /// Proposed environments other than production.
    case environments
    /// Proposed run setup for Play.
    case runSetup
    /// Suggested skills to pick.
    case skills

    /// Most urgent first: an agent stuck mid-work beats a review that can wait.
    public var priority: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }

    public var title: String {
        switch self {
        case .asks: "An agent asks a question"
        case .blocked: "An agent is blocked"
        case .stopped: "An agent stopped"
        case .outOfUsage: "An agent ran out of usage"
        case .idle: "An agent is idle with no report"
        case .yourTurn: "An agent finished its turn"
        case .check: "A finished task needs your check"
        case .plan: "A plan is ready to review"
        case .blueprint: "The project blueprint needs approval"
        case .production: "A production environment is proposed"
        case .environments: "Environments are proposed"
        case .runSetup: "Run setup for Play is proposed"
        case .skills: "Skills are suggested"
        }
    }

    /// The reason an agent in this state gives, or nil when it doesn't wait on the person.
    public static func from(_ state: AgentState, hasSuggestion: Bool = false) -> WaitReason? {
        switch state {
        case .waitingOnYou: .asks
        case .blocked: .blocked
        case .stopped: .stopped
        case .idle: .idle
        case .yourTurn: .yourTurn
        case .outOfUsage: hasSuggestion ? .outOfUsage : nil
        case .working, .completed, .paused: hasSuggestion ? .outOfUsage : nil
        }
    }

    /// Distinct reasons, most urgent first.
    public static func ordered(_ reasons: some Sequence<WaitReason>) -> [WaitReason] {
        Set(reasons).sorted { $0.priority < $1.priority }
    }

    /// One line for a tooltip or an accessibility label: "An agent asks a question; a plan is ready to review".
    public static func summary(_ reasons: some Sequence<WaitReason>) -> String {
        let titles = ordered(reasons).map(\.title)
        guard let first = titles.first else { return "" }
        return ([first] + titles.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() }).joined(separator: "; ")
    }
}
