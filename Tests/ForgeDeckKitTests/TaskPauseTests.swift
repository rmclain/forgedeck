import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct TaskPauseTests {
    @Test func checksThatAllPassedCollapseToAMark() {
        var gate = TaskGate(run: UUID())
        #expect(!gate.allPassed, "no check ran")
        gate.verify = .passed
        gate.verifySummary = "Run Tests passed"
        #expect(gate.allPassed)
        gate.review = .skipped
        #expect(gate.allPassed)
        gate.review = .running
        #expect(!gate.allPassed, "a review still running stays a line")
        gate.review = .passed
        gate.verify = .failed
        #expect(!gate.allPassed, "a failed check stays a line")
    }

    @Test func pausePressesEscAndResumeNamesTheTask() {
        #expect(TaskPause.interrupt == "\u{1b}")
        let line = TaskPause.resumeLine(task: "5")
        #expect(line.contains("task 5"))
        #expect(!line.contains("\n"), "one line, so the agent gets it as one message")
    }
}
