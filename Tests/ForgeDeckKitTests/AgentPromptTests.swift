import Foundation
import Testing
@testable import ForgeDeckKit

@Suite("Answering agents from away")
struct AgentPromptTests {
    let permission = """
    ⏺ Bash(npm run test -- --watch=false)
    ╭──────────────────────────────────────────────────────────╮
    │ Bash command                                             │
    │                                                          │
    │   npm run test -- --watch=false                          │
    │                                                          │
    │ Do you want to proceed?                                  │
    │ ❯ 1. Yes                                                 │
    │   2. Yes, and don't ask again for npm run test commands  │
    │   3. No, and tell Claude what to do differently (esc)    │
    ╰──────────────────────────────────────────────────────────╯
    """

    @Test("A permission menu in a box reads as its question and numbered choices")
    func readsBoxedMenu() throws {
        let prompt = try #require(AgentPrompt.read(permission))
        #expect(prompt.question == "Do you want to proceed?")
        #expect(prompt.choices.map(\.number) == [1, 2, 3])
        #expect(prompt.choices[0].label == "Yes")
        #expect(prompt.choices[2].label.hasPrefix("No, and tell Claude"))
    }

    @Test("A menu answer is pressed as its digit: by number or by the choice's words")
    func repliesToMenu() throws {
        let prompt = try #require(AgentPrompt.read(permission))
        #expect(try prompt.reply(to: "1") == .key("1"))
        #expect(try prompt.reply(to: " 2. ") == .key("2"))
        #expect(try prompt.reply(to: "yes") == .key("1"), "an exact label wins over a longer one that starts the same")
        #expect(try prompt.reply(to: "No") == .key("3"), "words that start one choice pick it")
        #expect(throws: AgentPrompt.PromptError.self) { try prompt.reply(to: "4") }
        #expect(throws: AgentPrompt.PromptError.self) { try prompt.reply(to: "run the other tests") }
        #expect(throws: AgentPrompt.PromptError.self) { try prompt.reply(to: "  ") }
    }

    @Test("A numbered list in the agent's own reply is not a menu")
    func numberedSummaryIsNotMenu() throws {
        let summary = """
        I made these changes:
        1. Added the theme toggle
        2. Stored the choice per embed
        Want me to also update the docs?
        >
        """
        let prompt = AgentPrompt.read(summary)
        #expect(prompt?.choices.isEmpty == true)
        #expect(prompt?.question == "Want me to also update the docs?")
        #expect(try prompt?.reply(to: "yes, and the README") == .text("yes, and the README"))
    }

    @Test("A Codex-style menu with its own marker, and a footer under it")
    func readsMarkerMenuWithFooter() throws {
        let screen = """
        Allow command?
        › 1. Yes, proceed
          2. No, tell Codex what to do
        Press enter to confirm or esc to cancel
        """
        let prompt = try #require(AgentPrompt.read(screen))
        #expect(prompt.question == "Allow command?")
        #expect(prompt.choiceLine == "1. Yes, proceed · 2. No, tell Codex what to do")
        #expect(AgentPrompt(json: prompt.jsonValue) == prompt, "survives the trip over IPC")
    }

    @Test("A screen with no question has no prompt")
    func noQuestion() {
        #expect(AgentPrompt.read("Compiling…\nBuild complete!\n") == nil)
    }

    @Test("Plan answers given on the command line map to the review sheet's keys")
    func planAnswerArguments() throws {
        let parsed = try #require(FeaturePlans.answerArgument("2.1=WCAG AAA"))
        #expect(parsed.key == FeaturePlans.answerKey(step: "2", index: 0))
        #expect(parsed.answer == "WCAG AAA")
        #expect(FeaturePlans.answerArgument("2.1.2=a=b")?.key == FeaturePlans.answerKey(step: "2.1", index: 1))
        #expect(FeaturePlans.answerArgument("2.1=a=b")?.answer == "a=b")
        for bad in ["2=yes", "2.0=yes", ".1=yes", "2.1=", "no equals"] {
            #expect(FeaturePlans.answerArgument(bad) == nil, "\(bad)")
        }
        var plan = FeaturePlan(request: "Dark mode")
        plan.steps = [FeaturePlan.Step(id: "1", title: "Tokens"), FeaturePlan.Step(id: "2", title: "Contrast")]
        plan.steps[1].questions = [.init(question: "Which level?", prediction: "WCAG AA")]
        #expect(FeaturePlans.unknownAnswers([parsed.key: "WCAG AAA"], in: plan).isEmpty)
        #expect(FeaturePlans.unknownAnswers([FeaturePlans.answerKey(step: "1", index: 0): "x"], in: plan) == ["1.1"])
        #expect(FeaturePlans.applyAnswers([parsed.key: parsed.answer], to: plan).steps[1].questions?.first?.answer == "WCAG AAA")
    }
}
