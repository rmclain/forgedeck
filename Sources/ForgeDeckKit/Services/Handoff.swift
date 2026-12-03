import Foundation

// Moving a plan task from one agent to another, checking a finished task, and having another agent review it.
//
// Handoff: before the next agent starts, ForgeDeck commits the work tree as a WIP commit on the plan's branch, so
// the new agent starts from a named commit instead of an anonymous diff. Never on the default branch (a plan branch
// is made first), never pushed, and never with files that look like secrets.
//
// Check: the product's approved check command, run by ForgeDeck itself, so "done" is something ForgeDeck saw and
// not only what the agent reported.
//
// Review: a different agent reads the task's change and writes a short review file. Important findings become a
// new step right after the task, marked as added by the reviewer.

public struct HandoffGit: Sendable {
    public let runner: any ProcessRunning
    public let git: URL

    public init(runner: any ProcessRunning = SystemProcessRunner(), git: URL? = nil) {
        self.runner = runner
        self.git = git ?? ExecutableLocator.find("git") ?? URL(fileURLWithPath: "/usr/bin/git")
    }

    private var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        env["LC_ALL"] = "C"
        return env
    }

    @discardableResult
    func run(_ arguments: [String], in path: String, timeout: TimeInterval = 30) async -> ProcessResult? {
        try? await runner.run(ProcessRequest(executable: git, arguments: arguments, workingDirectory: URL(fileURLWithPath: path),
                                             environment: environment, timeout: timeout))
    }

    public func head(_ path: String) async -> String? {
        guard let result = await run(["rev-parse", "HEAD"], in: path), result.ok else { return nil }
        let sha = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return GitService.isRevision(sha) ? sha : nil
    }

    /// The checked-out branch. nil when HEAD is detached.
    public func branch(_ path: String) async -> String? {
        guard let result = await run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: path), result.ok else { return nil }
        let name = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The default branch: origin's HEAD when known, else main or master if one exists.
    public func defaultBranch(_ path: String) async -> String? {
        if let result = await run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: path), result.ok {
            let name = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if let slash = name.firstIndex(of: "/") { return String(name[name.index(after: slash)...]) }
        }
        for name in ["main", "master"] {
            if let result = await run(["rev-parse", "--verify", "--quiet", "refs/heads/" + name], in: path), result.ok { return name }
        }
        return nil
    }

    /// Paths with changes, from `git status --porcelain=v1 -z`: tracked changes, and untracked files apart.
    func changes(_ path: String) async -> (tracked: Bool, untracked: [String])? {
        guard let result = await run(["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: path), result.ok else { return nil }
        var tracked = false
        var untracked: [String] = []
        var entries = result.stdout.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let entry = entries.popFirst() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            let file = String(entry.dropFirst(3))
            if code == "??" { untracked.append(file) } else { tracked = true }
            // A rename or copy is followed by its old path.
            if code.contains("R") || code.contains("C") { _ = entries.popFirst() }
        }
        return (tracked, untracked)
    }

    public enum Outcome: Hashable, Sendable {
        /// Committed: the commit, the branch it is on, and files left out because they look private.
        case committed(sha: String, branch: String, leftOut: [String])
        /// Nothing to commit; the branch the work is on.
        case clean(branch: String)
        case failed(String)
    }

    /// The branch name for a plan: `forgedeck/<plan words>-<id>`.
    public static func planBranch(_ plan: FeaturePlan) -> String {
        let words = Slug.make(plan.name).split(separator: "-").prefix(5).joined(separator: "-")
        return "forgedeck/" + (words.isEmpty ? "plan" : words) + "-" + plan.id.uuidString.prefix(8).lowercased()
    }

    /// Untracked files a WIP commit leaves out: secrets, keys, environment files, and anything large.
    public static func leaveOut(_ file: String, size: Int?) -> Bool {
        let name = (file as NSString).lastPathComponent.lowercased()
        let privateNames = [".env", ".npmrc", ".pypirc", ".netrc", "id_rsa", "id_ed25519", "credentials", "secrets", "service-account"]
        let privateExtensions = ["pem", "key", "p12", "pfx", "keystore", "jks", "mobileprovision", "p8"]
        if privateNames.contains(where: { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "-") }) { return true }
        if privateExtensions.contains((name as NSString).pathExtension) { return true }
        if let size, size > 5_000_000 { return true }
        return false
    }

    /// Commits the work tree as a WIP commit, on a plan branch when the checkout is on its default branch or detached.
    public func wipCommit(_ path: String, plan: FeaturePlan, message: String) async -> Outcome {
        guard let changes = await changes(path) else { return .failed("This folder is not a Git repository, or Git could not read it.") }
        var branch = await branch(path)
        let defaultBranch = await defaultBranch(path)
        if branch == nil || branch == defaultBranch {
            let name = Self.planBranch(plan)
            let exists = await run(["rev-parse", "--verify", "--quiet", "refs/heads/" + name], in: path)?.ok == true
            // switch carries the uncommitted work along; an existing plan branch must be where HEAD already is.
            let switched = exists ? await run(["switch", name], in: path) : await run(["switch", "-c", name], in: path)
            guard switched?.ok == true else {
                return .failed("Could not move to the plan branch \(name): " + (switched?.stderr.trimmingCharacters(in: .whitespacesAndNewlines) ?? "git failed"))
            }
            branch = name
        }
        let current = branch ?? Self.planBranch(plan)
        var leftOut: [String] = []
        var add: [String] = []
        for file in changes.untracked {
            let size = (try? FileManager.default.attributesOfItem(atPath: (path as NSString).appendingPathComponent(file)))?[.size] as? Int
            if Self.leaveOut(file, size: size) { leftOut.append(file) } else { add.append(file) }
        }
        guard changes.tracked || !add.isEmpty else { return .clean(branch: current) }
        if changes.tracked { await run(["add", "--update"], in: path) }
        for chunk in stride(from: 0, to: add.count, by: 200) {
            await run(["add", "--"] + add[chunk..<min(chunk + 200, add.count)], in: path)
        }
        // Hooks may lint or test; a WIP commit marks where an agent stopped, so they are skipped.
        guard let commit = await run(["-c", "user.useConfigOnly=false", "commit", "--no-verify", "--quiet", "-m", message], in: path, timeout: 60),
              commit.ok else {
            return .failed("git commit failed. The work is still in the folder, uncommitted.")
        }
        guard let sha = await head(path) else { return .failed("The commit was made but its id could not be read.") }
        return .committed(sha: sha, branch: current, leftOut: leftOut)
    }
}

public enum Handoff {
    /// The WIP commit's message.
    public static func commitMessage(step: FeaturePlan.Step, from: String, reason: String) -> String {
        "WIP: handoff from \(AgentCatalog.name(from)) (\(reason)), task \(step.id)\n\n\(step.title)\n\nCommitted by \(Brand.name) so the next agent starts from it. Not reviewed."
    }

    /// What the next agent is told, in the task prompt's review notes.
    public static func note(from: String, to: String, reason: String, outcome: HandoffGit.Outcome?, checkpointAge: TimeInterval?) -> String {
        var lines = ["Handoff: \(AgentCatalog.name(from)) stopped partway through this task (\(reason)). You are \(AgentCatalog.name(to)), continuing it."]
        switch outcome {
        case .committed(let sha, let branch, let leftOut)?:
            lines.append("Its unfinished work is in commit \(sha.prefix(12)) on branch \(branch). Start with `git show --stat \(sha.prefix(12))`, then read what you need of it.")
            if !leftOut.isEmpty { lines.append("Files left out of that commit because they look private: \(leftOut.prefix(5).joined(separator: ", ")). Don't commit them.") }
        case .clean(let branch)?:
            lines.append("It left no uncommitted changes. You are on branch \(branch).")
        case .failed(let why)?:
            lines.append("ForgeDeck could not commit its work (\(why)). Run `git status` and `git diff` first.")
        case nil:
            lines.append("Run `git status` and `git diff` first.")
        }
        if let checkpointAge {
            lines.append("Its last checkpoint is \(Int(checkpointAge / 60)) minutes old, so it may not list its newest work.")
        } else {
            lines.append("It wrote no checkpoint for this task.")
        }
        lines.append("Check that work before you build on it: finish or fix what it started, don't redo it. Write your own checkpoint as the task prompt says.")
        return lines.joined(separator: " ")
    }
}

// MARK: Checking a finished task

public enum TaskCheck {
    public struct Result: Hashable, Sendable {
        public var passed: Bool
        /// One line for the step row.
        public var summary: String
        /// The end of the output, for the agent that fixes it. Secrets the redactor knows are masked.
        public var tail: String
    }

    /// The product's check command: the one chosen, else an approved local action whose name says test or check.
    public static func recipe(for product: Product) -> ActionRecipe? {
        let usable = product.recipes.filter { $0.isApproved && $0.executor == .local && !$0.opensInTerminal && $0.safety < .remoteWrite }
        if let chosen = product.checkRecipeID { return usable.first { $0.id == chosen } }
        let words = ["test", "check", "verify", "lint", "ci"]
        return usable.first { recipe in
            let label = recipe.label.lowercased()
            let labelWords = label.split(whereSeparator: { !$0.isLetter }).map(String.init)
            return words.contains { word in labelWords.contains { $0 == word || $0 == word + "s" || $0 == word + "ing" } }
        }
    }

    /// Why a recipe cannot run unattended, or nil when it can.
    public static func problem(_ recipe: ActionRecipe) -> String? {
        if !recipe.variableKeys.isEmpty { return "\(recipe.label) needs variables, so it runs only when you start it" }
        if recipe.steps.contains(where: { $0.first.map { ExecutableLocator.find($0) == nil } ?? true }) {
            return "\(recipe.steps.first?.first ?? "Its program") is not installed"
        }
        return nil
    }

    /// Runs each step in the checkout, stopping at the first that fails. No shell, no variables, no secrets.
    public static func run(_ recipe: ActionRecipe, checkout: String, runner: any ProcessRunning = SystemProcessRunner()) async -> Result {
        if let problem = problem(recipe) { return Result(passed: false, summary: problem, tail: "") }
        let base = URL(fileURLWithPath: checkout, isDirectory: true)
        let directory = recipe.workingSubdirectory.isEmpty ? base : base.appending(path: recipe.workingSubdirectory, directoryHint: .isDirectory)
        var output = ""
        for step in recipe.steps {
            guard let name = step.first, let program = ExecutableLocator.find(name) else { break }
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = ([program.deletingLastPathComponent().path] + ExecutableLocator.searchPaths + [environment["PATH"] ?? ""]).joined(separator: ":")
            environment["CI"] = "1"
            let request = ProcessRequest(executable: program, arguments: Array(step.dropFirst()), workingDirectory: directory,
                                         environment: environment, timeout: min(recipe.timeoutSeconds, 1_800), maxOutputBytes: 2_000_000)
            let result: ProcessResult
            do { result = try await runner.run(request) } catch {
                return Result(passed: false, summary: "\(recipe.label) could not start: \(error.localizedDescription)", tail: "")
            }
            output += result.stdout + (result.stderr.isEmpty ? "" : "\n" + result.stderr)
            if !result.ok {
                let why = result.timedOut ? "timed out" : "failed with exit code \(result.exitCode)"
                return Result(passed: false, summary: "\(recipe.label) \(why)", tail: tail(output))
            }
        }
        return Result(passed: true, summary: "\(recipe.label) passed", tail: tail(output))
    }

    /// The last 60 lines, plain text, with token-looking strings masked.
    public static func tail(_ text: String, lines: Int = 60) -> String {
        let plain = Toolbox.stripANSI(text).split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
        return Redactor().redact(plain)
    }

    /// The note for the agent that fixes a failed check.
    public static func fixNote(_ result: Result) -> String {
        "ForgeDeck ran the check command after you reported this task completed: \(result.summary). The task is not done until it passes. "
            + "The end of its output:\n```\n\(result.tail.isEmpty ? "(no output)" : result.tail)\n```\nFix the cause, run it yourself, and write a new checkpoint."
    }
}

// MARK: Review by another agent

public enum TaskReview {
    public struct Finding: Codable, Hashable, Sendable {
        public var severity: String
        public var file: String?
        public var summary: String

        public var isImportant: Bool { severity.lowercased() == "important" }
    }

    public struct File: Codable, Hashable, Sendable {
        public var plan: UUID
        public var task: String
        public var run: UUID
        public var verdict: String
        public var findings: [Finding]
    }

    public static func path(_ plan: FeaturePlan, step: FeaturePlan.Step) -> String {
        PlanWorkspace.path(plan) + "/reviews/task-" + step.id + ".json"
    }

    /// The reviewer's first message. It reads the change and writes one file; it changes no code.
    public static func prompt(_ plan: FeaturePlan, step: FeaturePlan.Step, run: UUID, author: String, base: String?) -> String {
        let range = base.map { "`git diff \($0.prefix(12))` (the change since the task started, committed or not)" } ?? "`git diff HEAD~1` and `git status` (the task's change)"
        return """
        Review ONE finished task in this repository. Change no code and no other file; you only write the review file below.
        The task: \(step.id) — \(step.title). Its definition and acceptance criteria are in `\(PlanWorkspace.path(plan))/tasks/\(PlanWorkspace.taskName(step))`, \
        and the author's report is `\(PlanWorkspace.path(plan))/checkpoints/task-\(step.id).json`. \(AgentCatalog.name(author)) wrote it.
        Read the change with \(range). Look for bugs a user would hit: wrong behavior, crashes, data loss, security holes, \
        acceptance criteria not actually met, and tests that don't test what they claim. Skip style and naming.
        Severity "important" is for a real defect with a concrete failing case; everything else is "minor". At most 8 findings. \
        Don't report what you can't point at in the change.
        Write `\(path(plan, step: step))` (create the folder) as JSON, without Markdown fences:
        {"plan":"\(plan.id.uuidString)","task":"\(step.id)","run":"\(run.uuidString)","verdict":"pass","findings":[{"severity":"important","file":"relative/path","summary":"What is wrong and the case that shows it"}]}
        verdict is "pass" when there is no important finding, otherwise "changes". Then stop.
        """
    }

    public enum Outcome: Hashable, Sendable {
        case none
        case review(File)
        case problem(String)
    }

    /// The review file for `run`, checked like a checkpoint: no symlinks, small, the right plan, task, and run.
    public static func read(_ plan: FeaturePlan, step: FeaturePlan.Step, run: UUID, folder: String, since: Date) -> Outcome {
        guard let url = try? PlanWorkspace.safeURL(folder: folder, relative: path(plan, step: step)),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let written = attrs[.modificationDate] as? Date, written >= since else { return .none }
        guard attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: url) else { return .problem("The review file is not a small regular file.") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .problem("The review file is not in the review format.") }
        guard file.plan == plan.id, file.task == step.id, file.run == run else { return .problem("The review file is for another task or run.") }
        guard !Redactor.looksLikeSecret(String(decoding: data, as: UTF8.self)) else { return .problem("The review file holds text that looks like a secret.") }
        let findings = file.findings.prefix(8).map { finding in
            Finding(severity: finding.severity, file: finding.file.flatMap { FeaturePlans.isRelativePath($0) ? $0 : nil },
                    summary: String(finding.summary.prefix(500)))
        }
        return .review(File(plan: file.plan, task: file.task, run: file.run, verdict: file.verdict, findings: Array(findings)))
    }

    /// The summary for the step row.
    public static func summary(_ file: File, reviewer: String) -> String {
        let important = file.findings.filter(\.isImportant).count
        let minor = file.findings.count - important
        if important == 0 { return "Reviewed by \(AgentCatalog.name(reviewer)): no important findings" + (minor > 0 ? ", \(minor) minor" : "") }
        return "Reviewed by \(AgentCatalog.name(reviewer)): \(important) important finding\(important == 1 ? "" : "s")"
    }

    /// The step that fixes a review's important findings, placed right after the task. nil when there is nothing to fix.
    public static func fixStep(_ file: File, after step: FeaturePlan.Step, reviewer: String, in plan: FeaturePlan) -> FeaturePlan.Step? {
        let important = file.findings.filter(\.isImportant)
        guard !important.isEmpty else { return nil }
        let taken = Set(plan.steps.map(\.id))
        var id = step.id + "r"
        var n = 2
        while taken.contains(id) || !PlanWorkspace.validID(id) { id = step.id + "r\(n)"; n += 1 }
        let list = important.map { "- " + ($0.file.map { "`\($0)`: " } ?? "") + $0.summary }.joined(separator: "\n")
        var fix = FeaturePlan.Step(id: String(id.prefix(20)), title: "Fix the review findings in task \(step.id)",
                                   detail: String(("\(AgentCatalog.name(reviewer)) reviewed task \(step.id) (\(step.title)) and found:\n\(list)\n\n"
                                            + "Acceptance: each finding is fixed or shown not to be a defect (say why in the checkpoint), and the task's own checks still pass.").prefix(1_500)),
                                   files: Array(Set(important.compactMap(\.file))).sorted())
        fix.reviewOf = step.id
        return fix
    }
}

extension PlanWorkspace {
    /// The commit the task's run started from, recorded when it was dispatched.
    public static func dispatchBase(_ plan: FeaturePlan, step: FeaturePlan.Step, folder: String) -> (run: UUID, base: String?)? {
        guard let url = try? safeURL(folder: folder, relative: path(plan) + "/dispatch/task-" + step.id + ".json"),
              let data = try? Data(contentsOf: url), data.count <= 4_096,
              let dispatch = try? JSONDecoder().decode(Dispatch.self, from: data) else { return nil }
        return (dispatch.run, dispatch.base)
    }
}

/// HEAD read from the repository's files, with no process: fast enough to call while starting a task.
public enum GitHead {
    public static func read(_ path: String) -> String? {
        var gitDir = URL(fileURLWithPath: path).appending(path: ".git")
        // A worktree or submodule has a .git file pointing at its real folder.
        if let text = try? String(contentsOf: gitDir, encoding: .utf8), text.hasPrefix("gitdir:") {
            let target = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
            gitDir = target.hasPrefix("/") ? URL(fileURLWithPath: target) : URL(fileURLWithPath: path).appending(path: target)
        }
        guard let head = try? String(contentsOf: gitDir.appending(path: "HEAD"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard head.hasPrefix("ref: ") else { return GitService.isRevision(head) ? head : nil }
        let ref = String(head.dropFirst(5))
        guard !ref.contains(".."), ref.hasPrefix("refs/") else { return nil }
        // A linked worktree keeps shared refs in the common folder.
        var folders = [gitDir]
        if let common = try? String(contentsOf: gitDir.appending(path: "commondir"), encoding: .utf8) {
            let c = common.trimmingCharacters(in: .whitespacesAndNewlines)
            folders.append(c.hasPrefix("/") ? URL(fileURLWithPath: c) : gitDir.appending(path: c))
        }
        for folder in folders {
            if let sha = try? String(contentsOf: folder.appending(path: ref), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               GitService.isRevision(sha) { return sha }
            if let packed = try? String(contentsOf: folder.appending(path: "packed-refs"), encoding: .utf8) {
                for line in packed.split(separator: "\n") where line.hasSuffix(" " + ref) {
                    let sha = String(line.prefix { $0 != " " })
                    if GitService.isRevision(sha) { return sha }
                }
            }
        }
        return nil
    }
}
