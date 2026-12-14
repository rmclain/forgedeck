import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct WaitReasonTests {
    @Test func agentStatesThatNeedThePersonHaveAReason() {
        #expect(WaitReason.from(.waitingOnYou("Keep it?")) == .asks)
        #expect(WaitReason.from(.blocked("needs a login")) == .blocked)
        #expect(WaitReason.from(.stopped("exited 1")) == .stopped)
        #expect(WaitReason.from(.idle) == .idle)
        #expect(WaitReason.from(.yourTurn) == .yourTurn)
        #expect(WaitReason.from(.working) == nil)
        #expect(WaitReason.from(.outOfUsage(resetsAt: nil)) == nil)
    }

    @Test func aFailoverSuggestionWaitsAsOutOfUsage() {
        #expect(WaitReason.from(.outOfUsage(resetsAt: nil), hasSuggestion: true) == .outOfUsage)
        #expect(WaitReason.from(.working, hasSuggestion: true) == .outOfUsage)
    }

    @Test func anAgentQuestionComesBeforeAReview() {
        let ordered = WaitReason.ordered([.skills, .plan, .asks, .plan, .production])
        #expect(ordered == [.asks, .plan, .production, .skills])
    }

    @Test func theSummaryListsEveryReasonInWords() {
        #expect(WaitReason.summary([.plan, .asks]) == "An agent asks a question; a plan is ready to review")
        #expect(WaitReason.summary([WaitReason]()) == "")
    }
}
