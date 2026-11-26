import Foundation

/// App-owned task definitions and agent-owned reports. No conversation transcript is required to resume.
public enum PlanWorkspace {
    public static let importInstructions = """
    Convert our feature brief into an implementation plan. Return only a JSON object, without Markdown fences:
    {"title":"Feature title","summary":"Short approach and essential constraints","steps":[{"id":"1","title":"Task title","detail":"Scope, dependencies on earlier tasks, and explicit testable acceptance criteria","files":["relative/path.swift"],"optional":false}],"questions":[],"risks":[]}
    Use 1–30 tasks in dependency order, each independently verifiable. Put cross-task constraints in the summary and task-specific requirements in detail. Title limit 200 characters, summary 2,000, detail 1,500 per task, at most 20 relative files per task. Ask clarifying questions before producing the final plan if necessary. Preserve every requirement; explicitly flag scope that cannot fit. Do not implement code.
    """
    public static let root = ".forgedeck/plans"
    public static let maxBriefCharacters = 250_000

    public struct Checkpoint: Codable, Hashable, Sendable {
        public enum Status: String, Codable, Sendable { case working, blocked, paused, completed }
        public var plan: UUID
        public var revision: String
        public var task: String
        public var run: UUID
        public var status: Status
        public var summary: String
        public var changedFiles: [String]
        public var checks: [String]
        public var unverified: [String]
        public var blockers: [String]
        public var nextAction: String
    }

    public struct Report: Hashable, Sendable {
        public var checkpoint: Checkpoint
        public var written: Date
        public var checkoutPath: String
    }

    public static func path(_ plan: FeaturePlan) -> String { root + "/" + plan.id.uuidString }
    public static func revision(_ plan: FeaturePlan) -> String { String(plan.requestedAt.timeIntervalSince1970) }
    public static func taskName(_ step: FeaturePlan.Step) -> String { "task-\(step.id).md" }
    public static func checkpointPaths(_ plan: FeaturePlan) -> [String] {
        plan.steps.map { path(plan) + "/checkpoints/task-\($0.id).json" }
    }

    /// Reject symlinks at every component before reading or writing agent-controlled paths.
    static func safeURL(folder: String, relative: String) throws -> URL {
        guard FeaturePlans.isRelativePath(relative), !relative.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        for component in relative.split(separator: "/") {
            url.append(path: String(component))
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        return url
    }

    static func write(_ data: Data, folder: String, relative: String) throws {
        let url = try safeURL(folder: folder, relative: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func save(_ plan: FeaturePlan, folder: String) throws {
        let base = path(plan)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(Data(plan.request.utf8), folder: folder, relative: base + "/brief.md")
        try write(encoder.encode(plan), folder: folder, relative: base + "/plan.json")
        let decisions = try safeURL(folder: folder, relative: base + "/decisions.md")
        if !FileManager.default.fileExists(atPath: decisions.path) {
            try write(Data("# Decisions\n\nRecord decisions affecting later tasks in checkpoint summaries. ForgeDeck owns this file.\n".utf8), folder: folder, relative: base + "/decisions.md")
        }
        for step in plan.steps {
            guard validID(step.id) else { throw CocoaError(.fileWriteInvalidFileName) }
            let text = """
            # \(step.title)

            Plan: \(plan.id.uuidString)
            Revision: \(revision(plan))
            Task: \(step.id)
            Status: \(step.isDone ? "reported complete" : step.isSkipped ? "deferred" : "pending")

            ## Feature summary
            \(plan.summary ?? plan.name)

            ## Scope and acceptance criteria
            \(step.detail ?? "Read the relevant code and establish verifiable acceptance criteria before changing it.")

            ## Relevant files
            \((step.files ?? []).joined(separator: "\n"))

            ## Review notes
            \(step.note ?? "None.")
            """
            try write(Data(text.utf8), folder: folder, relative: base + "/tasks/" + taskName(step))
        }
        let checkpoints = try safeURL(folder: folder, relative: base + "/checkpoints")
        try FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 20 && id != "." && id != ".." && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    struct Dispatch: Codable { var run: UUID; var revision: String; var started: Date }

    public static func prepareTask(_ plan: FeaturePlan, step: FeaturePlan.Step, folder: String) throws -> UUID {
        guard validID(step.id), !step.isDone, !step.isSkipped else { throw CocoaError(.fileWriteInvalidFileName) }
        let run = UUID()
        try write(JSONEncoder().encode(Dispatch(run: run, revision: revision(plan), started: .now)), folder: folder,
                  relative: path(plan) + "/dispatch/task-" + step.id + ".json")
        return run
    }

    public static func read(_ product: Product) -> [Report] {
        var result: [Report] = []
        for checkout in product.checkouts {
            for plan in product.plans ?? [] {
                for (step, relative) in zip(plan.steps, checkpointPaths(plan)) {
                    guard validID(step.id), let url = try? safeURL(folder: checkout.path, relative: relative),
                          let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                          attrs[.type] as? FileAttributeType == .typeRegular,
                          let size = attrs[.size] as? NSNumber, size.intValue <= 64 * 1024,
                          let written = attrs[.modificationDate] as? Date, written >= plan.requestedAt,
                          let data = try? Data(contentsOf: url),
                          let checkpoint = try? JSONDecoder().decode(Checkpoint.self, from: data),
                          checkpoint.plan == plan.id, checkpoint.task == step.id,
                          checkpoint.revision == revision(plan), !step.isSkipped,
                          let dispatchURL = try? safeURL(folder: checkout.path, relative: path(plan) + "/dispatch/task-" + step.id + ".json"),
                          let dispatchData = try? Data(contentsOf: dispatchURL), dispatchData.count <= 4_096,
                          let dispatch = try? JSONDecoder().decode(Dispatch.self, from: dispatchData),
                          checkpoint.run == dispatch.run, dispatch.revision == revision(plan), written >= dispatch.started,
                          checkpoint.changedFiles.allSatisfy(FeaturePlans.isRelativePath),
                          !Redactor.looksLikeSecret(String(decoding: data, as: UTF8.self)) else { continue }
                    result.append(Report(checkpoint: checkpoint, written: written, checkoutPath: checkout.path))
                }
            }
        }
        return result.sorted { $0.written < $1.written }
    }

    /// Keep an immutable local copy of every observed checkpoint for review and recovery.
    public static func archive(_ reports: [Report], product: Product) throws {
        for checkout in product.checkouts {
            for report in reports where report.checkoutPath == checkout.path {
                guard let plan = product.plans?.first(where: { $0.id == report.checkpoint.plan }) else { continue }
                let relative = path(plan) + "/history/task-" + report.checkpoint.task + "-" + String(report.written.timeIntervalSince1970) + ".json"
                let url = try safeURL(folder: checkout.path, relative: relative)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try write(JSONEncoder().encode(report.checkpoint), folder: checkout.path, relative: relative)
                }
            }
            for plan in product.plans ?? [] {
                let summaries = reports.filter { $0.checkoutPath == checkout.path && $0.checkpoint.plan == plan.id }
                guard !summaries.isEmpty else { continue }
                let text = "# Task handoffs and decisions\n\nAgent-reported context, maintained by ForgeDeck.\n\n" + summaries.map {
                    "## Task \($0.checkpoint.task) · \($0.checkpoint.status.rawValue)\n\n\($0.checkpoint.summary)\n\nNext: \($0.checkpoint.nextAction)"
                }.joined(separator: "\n\n")
                let relative = path(plan) + "/decisions.md"
                let url = try safeURL(folder: checkout.path, relative: relative)
                if (try? String(contentsOf: url, encoding: .utf8)) != text {
                    try write(Data(text.utf8), folder: checkout.path, relative: relative)
                }
            }
        }
    }

    /// Only explicit, verified completion is translated into the existing progress importer.
    public static func completionReports(_ reports: [Report]) -> [IssueReports.Report] {
        reports.compactMap { report in
            let c = report.checkpoint
            guard c.status == .completed, !c.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !c.checks.isEmpty, c.checks.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  c.blockers.isEmpty, c.unverified.isEmpty else { return nil }
            return IssueReports.Report(entries: [], steps: [.init(plan: c.plan.uuidString, step: c.task, summary: c.summary)], written: report.written)
        }
    }

    public static func taskPrompt(_ plan: FeaturePlan, step: FeaturePlan.Step, run: UUID, note: String? = nil) -> String {
        let base = path(plan)
        return """
        ForgeDeck assigns ONE approved task: \(step.id) — \(step.title).
        Read `\(base)/tasks/\(taskName(step))`, `\(base)/decisions.md`, and this task's existing checkpoint if present.
        Read earlier task checkpoint summaries only when needed for dependencies. The full brief is `\(base)/brief.md`; consult only relevant sections if the task lacks necessary context.
        Review notes: \(note ?? "None.")
        Work only on this task. Inspect the actual code before resuming; a previous session may have stopped before reporting.
        ForgeDeck owns brief.md, plan.json, decisions.md and tasks/*.md. Do not edit them. Propose scope changes in your checkpoint and stop if they are necessary.
        Write `\(base)/checkpoints/task-\(step.id).json` atomically when starting, when blocked, and before stopping:
        {"plan":"\(plan.id.uuidString)","revision":"\(revision(plan))","task":"\(step.id)","run":"\(run.uuidString)","status":"working","summary":"What changed and decisions made","changedFiles":[],"checks":[],"unverified":[],"blockers":[],"nextAction":"Next concrete action"}
        Status is working, blocked, paused, or completed. Include repository-relative changedFiles and checks with commands and results. Record unmet acceptance criteria in unverified. completed requires all criteria satisfied, nonempty checks, and empty blockers and unverified. ForgeDeck imports this report automatically; completion remains agent-reported evidence. Never claim a check you did not run.
        Preserve useful earlier decisions and verification in the checkpoint when updating it. Do not use issues-done.json for this task. Stop after this task; ForgeDeck dispatches the next one. Do not push, deploy, or change GitHub issues.
        """
    }
}
