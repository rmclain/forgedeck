import Foundation

// Files a plan says it starts from, checked before it runs. A plan written from "the brief in docs/X.md" whose brief
// was never saved stalls on its first task, an hour later, with the agent asking for the file. This finds that
// before the plan is approved or a task starts.
//
// Inputs are file paths named in the plan's request or summary, and paths a step names that no step creates.
// A path is relative to the product's checkout unless it starts with / or ~/.

public enum PlanInputs {
    /// Repo-relative or absolute file paths with an extension, like `docs/BRIEF.md` or `/tmp/x.json`. URLs are not paths.
    static let pathPattern = try! NSRegularExpression(
        pattern: #"(?<![\w/.:~-])((?:~/|/)?(?:[\w.@-]+/)+[\w.@-]+\.[A-Za-z][A-Za-z0-9]{0,7})(?![\w/])"#)

    /// Words that mean a step makes the file, so its absence is expected.
    static let createWords = ["create", "add", "write", "new", "generate", "draft", "produce", "scaffold", "save", "record", "make", "output", "export", "update"]

    public static func paths(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return pathPattern.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }.filter { path in
            // Version numbers and domains are not files: a path needs a folder part that is not only digits.
            !path.split(separator: "/").dropLast().allSatisfy { $0.allSatisfy(\.isNumber) }
        }
    }

    /// The input files a plan names, without duplicates, in the order they appear.
    public static func inputs(of plan: FeaturePlan) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ path: String) { if seen.insert(path).inserted { result.append(path) } }

        for path in paths(in: plan.request + "\n" + (plan.summary ?? "")) { add(path) }

        // Paths in steps count only when no step makes them.
        let made = Set(plan.steps.flatMap { $0.files ?? [] })
        var stepPaths: [String] = []
        var created = Set<String>()
        for step in plan.steps {
            let text = step.title + ". " + (step.detail ?? "")
            for sentence in text.split(whereSeparator: { ".;\n".contains($0) }) {
                let found = paths(in: String(sentence))
                guard !found.isEmpty else { continue }
                let lower = sentence.lowercased()
                let makes = createWords.contains { word in lower.range(of: "\\b\(word)", options: .regularExpression) != nil }
                for path in found {
                    if makes { created.insert(path) } else { stepPaths.append(path) }
                }
            }
        }
        for path in stepPaths where !made.contains(path) && !created.contains(path) { add(path) }
        return result
    }

    /// Inputs that do not exist. `root` is the product's checkout folder; with none, relative paths are not checked.
    public static func missing(in plan: FeaturePlan, root: String?, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        inputs(of: plan).filter { path in
            guard let full = resolve(path, root: root) else { return false }
            return !fileExists(full)
        }
    }

    static func resolve(_ path: String, root: String?) -> String? {
        if path.hasPrefix("~/") { return NSString(string: path).expandingTildeInPath }
        if path.hasPrefix("/") { return path }
        guard let root, !root.isEmpty else { return nil }
        return URL(fileURLWithPath: root).appending(path: path).path
    }

    /// One line for the person or an agent.
    public static func message(_ missing: [String], plan: String) -> String {
        let list = missing.prefix(5).joined(separator: ", ") + (missing.count > 5 ? " and \(missing.count - 5) more" : "")
        return "Plan \u{201C}\(plan)\u{201D} names \(missing.count == 1 ? "a file" : "files") that \(missing.count == 1 ? "does" : "do") not exist: \(list). "
            + "Add \(missing.count == 1 ? "it" : "them") to the checkout, or edit the plan, before it runs."
    }
}
