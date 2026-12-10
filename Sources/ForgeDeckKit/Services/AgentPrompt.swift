import Foundation

// What an agent waiting at its prompt is asking, read from the end of its terminal, and how to answer it from
// somewhere else: a phone through Forge Remote, the CLI, or MCP. A numbered menu (a permission prompt, a multiple-choice
// question) is answered with the digit, as a key press. Anything else is typed as text and sent with Return.

public struct AgentPrompt: Codable, Hashable, Sendable {
    public struct Choice: Codable, Hashable, Sendable {
        public var number: Int
        public var label: String

        public init(number: Int, label: String) {
            self.number = number
            self.label = label
        }
    }

    /// The question line, or "" when the menu has none above it.
    public var question: String
    /// The numbered choices on screen, 1 first. Empty for a question answered in words.
    public var choices: [Choice]

    public init(question: String, choices: [Choice] = []) {
        self.question = question
        self.choices = choices
    }

    /// How many lines from the end a menu may start: a long permission prompt shows the command, the choices, and a footer.
    static let menuWindow = 18
    /// Lines a menu may have below its last choice: "Esc to cancel", a hint, a border.
    static let footerLines = 3

    /// The choices, one line: "1. Yes · 2. No".
    public var choiceLine: String { choices.map { "\($0.number). \($0.label)" }.joined(separator: " · ") }

    /// What the agent at the end of `text` asks, or nil when the screen shows no question.
    public static func read(_ text: String) -> AgentPrompt? {
        let lines = StopClassifier.lastLines(text, count: menuWindow).map(clean)
        if let menu = menu(in: lines) { return menu }
        return StopClassifier.question(in: text).map { AgentPrompt(question: $0) }
    }

    /// A drawn box puts a border on each side of a line; the selection marker sits before the number.
    static func clean(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃|╭╮╰╯ \t"))
    }

    static func choice(_ line: String) -> Choice? {
        let pattern = #"^[❯›>▶➜→*\s]*(\d)[.)]\s+(\S.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let numberRange = Range(match.range(at: 1), in: line), let number = Int(line[numberRange]),
              let labelRange = Range(match.range(at: 2), in: line) else { return nil }
        let label = line[labelRange].trimmingCharacters(in: CharacterSet(charactersIn: "│┃| \t"))
        return label.isEmpty ? nil : Choice(number: number, label: String(label.prefix(120)))
    }

    /// The last numbered menu on screen: choices 1, 2, … in order, near the end, with the question above it.
    static func menu(in lines: [String]) -> AgentPrompt? {
        guard let lastIndex = lines.lastIndex(where: { choice($0) != nil }),
              lines.count - 1 - lastIndex <= footerLines else { return nil }
        var start = lastIndex
        while start > 0, choice(lines[start - 1]) != nil { start -= 1 }
        let choices = lines[start...lastIndex].compactMap(choice)
        // A live menu draws its cursor on one choice. A numbered list in the agent's own reply has none.
        let marked = lines[start...lastIndex].contains { line in line.first.map { "❯›▶➜→>".contains($0) } == true }
        guard marked, choices.count >= 2, choices.map(\.number) == Array(1...choices.count) else { return nil }
        // The question is the nearest line above that asks something, else the line right above the menu.
        let above = lines[max(0, start - 6)..<start]
        let question = above.last { $0.hasSuffix("?") } ?? above.last ?? ""
        return AgentPrompt(question: String(question.prefix(200)), choices: choices)
    }

    // MARK: Answering

    public enum Reply: Equatable, Sendable {
        /// Press one key: the digit of a menu choice.
        case key(String)
        /// Type the text and press Return.
        case text(String)
    }

    /// What to send for `answer`: a menu choice by its number or its words, or text for a question asked in words.
    /// Throws with a sentence the person can act on when the answer fits no choice on screen.
    public func reply(to answer: String) throws -> Reply {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PromptError("Give an answer.") }
        guard !choices.isEmpty else { return .text(trimmed) }
        if let number = Int(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".)"))) {
            guard choices.contains(where: { $0.number == number }) else {
                throw PromptError("There is no choice \(number). It shows: \(choiceLine).")
            }
            return .key(String(number))
        }
        let lower = trimmed.lowercased()
        if let exact = choices.first(where: { $0.label.lowercased() == lower }) { return .key(String(exact.number)) }
        let starts = choices.filter { $0.label.lowercased().hasPrefix(lower) }
        if starts.count == 1 { return .key(String(starts[0].number)) }
        throw PromptError(starts.isEmpty
            ? "The agent shows choices, and \u{201C}\(trimmed.prefix(40))\u{201D} is not one: \(choiceLine). Reply with a number, or send esc first to type instead."
            : "\u{201C}\(trimmed.prefix(40))\u{201D} fits more than one choice: \(choiceLine). Reply with a number.")
    }

    public struct PromptError: Error, CustomStringConvertible, Equatable {
        public var description: String
        init(_ description: String) { self.description = description }
    }
}

// MARK: Over IPC

extension AgentPrompt {
    public var jsonValue: JSONValue {
        .object([
            "question": .string(question),
            "choices": .array(choices.map { .object(["number": .int($0.number), "label": .string($0.label)]) }),
        ])
    }

    public init?(json: JSONValue?) {
        guard let json, let question = json["question"]?.stringValue else { return nil }
        let choices = (json["choices"]?.arrayValue ?? []).compactMap { value -> Choice? in
            guard let number = value["number"]?.intValue, let label = value["label"]?.stringValue else { return nil }
            return Choice(number: number, label: label)
        }
        self.init(question: question, choices: choices)
    }
}
