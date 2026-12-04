import Foundation

// Plans an agent writes from a terminal. The person says "plan this out" in a session, the agent reads the code and
// runs `forgedeck plan add <product> <file>`. The app is the only writer of portfolio.json, so the CLI checks the plan
// the same way as a pasted or agent-written plan, then queues it as one file in <data folder>/inbox/plans. The app adds
// it to the product's Plans as ready to review within seconds, or when it next starts. Nothing runs until the person
// approves it there.

public enum PlanInbox {
    public struct Entry: Codable, Hashable, Sendable {
        public var productID: UUID
        /// For messages, and to find the product if its id ever changed. The id wins.
        public var productSlug: String
        public var plan: FeaturePlan
        /// "cli" today.
        public var source: String

        public init(productID: UUID, productSlug: String, plan: FeaturePlan, source: String = "cli") {
            self.productID = productID
            self.productSlug = productSlug
            self.plan = plan
            self.source = source
        }
    }

    public struct Pending: Hashable, Sendable {
        public var url: URL
        public var entry: Entry
    }

    public static func directory(_ location: StoreLocation) -> URL {
        location.directory.appending(path: "inbox/plans", directoryHint: .isDirectory)
    }

    /// Why a plan cannot be used, one problem per line, each something the agent can fix.
    public struct Refusal: Error, Sendable {
        public var problems: [String]
        public init(_ problems: [String]) { self.problems = problems }
    }

    /// The format an agent writes, for the CLI's help and the agent skill. The same fields as `.forgedeck/plan.json`,
    /// without the plan ID: ForgeDeck makes one.
    public static let format = """
    {"title": "Short name for the feature", "summary": "Two or three sentences: the approach and cross-task constraints.",
     "steps": [{"id": "1", "title": "What this step does", "detail": "What changes, dependencies, and how to check it is done",
                "files": ["src/example.ts"], "optional": false,
                "questions": [{"question": "A decision this step makes", "prediction": "What you will do if no one answers", "choices": ["Another answer"]}]}],
     "questions": ["Anything still open"], "risks": ["What could break"]}
    """

    /// Checks a plan an agent wrote and makes the ready plan the app will add. `brief` is what the person asked for;
    /// without one, the plan's title and summary stand in for it. Returns the problems when the plan cannot be used.
    public static func make(json data: Data, brief: String?, agent: String?, now: Date = .now) -> Result<FeaturePlan, Refusal> {
        guard data.count <= FeaturePlans.maxBytes else { return .failure(Refusal(["The plan is larger than 64 KB."])) }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(Refusal(["The plan is not a JSON object. Expected: " + format]))
        }
        var plan = FeaturePlan(request: "", createdAt: now)
        object["plan"] = plan.id.uuidString
        guard let normalized = try? JSONSerialization.data(withJSONObject: object) else { return .failure(Refusal(["The plan could not be read."])) }
        let parsed = FeaturePlans.parse(normalized, written: now)
        guard parsed.isUsable else {
            return .failure(Refusal(parsed.problems.map { $0.replacingOccurrences(of: FeaturePlans.relativePath, with: "The plan") }))
        }
        var request = (brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if request.isEmpty {
            request = [parsed.title, parsed.summary].compactMap { $0 }.joined(separator: "\n\n")
        }
        guard !request.isEmpty else { return .failure(Refusal(["Give the plan a title, or say what the person asked for with --brief."])) }
        guard request.count <= PlanWorkspace.maxBriefCharacters else { return .failure(Refusal(["The brief is longer than 250,000 characters."])) }
        guard !Redactor.looksLikeSecret(request) else { return .failure(Refusal(["The brief holds text that looks like a secret."])) }
        plan.request = request
        plan.startedWith = agent.flatMap { AgentCatalog.spec($0) == nil ? nil : $0 }
        plan = FeaturePlans.applyFiles([parsed], to: [plan]).plans[0]
        return .success(plan)
    }

    /// A plan of the product's that is not done, or one still queued, with the same name. Adding it again would be a repeat.
    public static func repeated(_ plan: FeaturePlan, product: Product, queued: [FeaturePlan]) -> FeaturePlan? {
        ((product.plans ?? []).filter { $0.phase != .done } + queued)
            .first { $0.name.caseInsensitiveCompare(plan.name) == .orderedSame }
    }

    /// Queues the plan for the product. Returns the entry as the app will save it (same plan id).
    @discardableResult
    public static func add(_ plan: FeaturePlan, to product: Product, location: StoreLocation) throws -> Entry {
        let folder = directory(location)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let entry = Entry(productID: product.id, productSlug: product.slug, plan: plan)
        let data = try JSONCoding.encoder(pretty: false).encode(entry)
        let name = "\(plan.createdAt.timeIntervalSince1970)-\(UUID().uuidString)"
        let temporary = folder.appending(path: ".\(name).tmp")
        try data.write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try FileManager.default.moveItem(at: temporary, to: folder.appending(path: "\(name).json"))
        return entry
    }

    /// Plans waiting for the app, oldest first. Files that cannot be read are returned in `unreadable`.
    public static func pending(_ location: StoreLocation) -> (items: [Pending], unreadable: [URL]) {
        let folder = directory(location)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        var items: [Pending] = [], unreadable: [URL] = []
        let decoder = JSONCoding.decoder()
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = folder.appending(path: name)
            if let data = try? Data(contentsOf: url), data.count <= 2 * 1024 * 1024,
               let entry = try? decoder.decode(Entry.self, from: data) {
                items.append(Pending(url: url, entry: entry))
            } else {
                unreadable.append(url)
            }
        }
        return (items.sorted { $0.entry.plan.createdAt < $1.entry.plan.createdAt }, unreadable)
    }

    /// The folder's modification date: changes when a file is added or removed. One stat, no reads.
    public static func stamp(_ location: StoreLocation) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: directory(location).path))?[.modificationDate] as? Date
    }

    public struct Outcome: Sendable {
        /// Plans added, with the product each went to, in the order they were queued.
        public var added: [(productID: UUID, plan: FeaturePlan)] = []
        /// Queued for a product that is gone, is a demo, or has no folder on this Mac. Dropped.
        public var dropped: [Entry] = []
        public var count: Int { added.count }
    }

    /// Adds each queued plan to its product's Plans, ready to review. A plan whose id is already there is skipped,
    /// so a file that was applied but not yet deleted (the app quit in between) is not added twice. Everything the
    /// CLI checked is checked again: the file sat in a folder the app does not own.
    public static func apply(_ pending: [Pending], to portfolio: inout Portfolio) -> Outcome {
        var outcome = Outcome()
        for item in pending {
            let entry = item.entry
            guard let index = portfolio.products.firstIndex(where: { $0.id == entry.productID })
                    ?? portfolio.products.firstIndex(where: { $0.slug == entry.productSlug && !entry.productSlug.isEmpty }),
                  !portfolio.products[index].isDemo, !portfolio.products[index].checkouts.isEmpty,
                  let plan = checked(entry.plan) else {
                outcome.dropped.append(entry)
                continue
            }
            var plans = portfolio.products[index].plans ?? []
            guard !plans.contains(where: { $0.id == plan.id }) else { continue }
            plans.append(plan)
            portfolio.products[index].plans = plans
            outcome.added.append((portfolio.products[index].id, plan))
        }
        return outcome
    }

    /// The queued plan run through the same checks as `make`, and reset to ready: whatever the file said about
    /// progress, approval, or a review, a plan from the terminal starts as one the person has not looked at.
    static func checked(_ queued: FeaturePlan) -> FeaturePlan? {
        struct Step: Encodable {
            var id: String; var title: String; var detail: String?; var files: [String]?; var optional: Bool?
            var questions: [FeaturePlan.Question]?
        }
        struct File: Encodable { var title: String?; var summary: String?; var steps: [Step]; var questions: [String]?; var risks: [String]? }
        let file = File(title: queued.title, summary: queued.summary,
                        steps: queued.steps.map { Step(id: $0.id, title: $0.title, detail: $0.detail, files: $0.files, optional: $0.optional,
                                                       questions: $0.questions.map { $0.map { FeaturePlan.Question(question: $0.question, prediction: $0.prediction, choices: $0.choices) } }) },
                        questions: queued.questions, risks: queued.risks)
        guard let data = try? JSONEncoder().encode(file),
              case .success(var plan) = make(json: data, brief: queued.request, agent: queued.startedWith, now: queued.createdAt) else { return nil }
        plan.id = queued.id
        return plan
    }

    public static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }
}
