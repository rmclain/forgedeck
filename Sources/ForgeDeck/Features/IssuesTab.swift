import ForgeDeckKit
import SwiftUI

// The Issues tab: a to-do list per product. Implement with the agent opens it in a terminal with the item;
// the agent asks about the item before it changes anything, and its done report moves the item to Done.
// Plan asks the agent for a plan first; see PlansView.swift. Copying to GitHub is off until turned on here.

extension AppModel {
    /// Shows the product's Issues tab with the cursor in the add field.
    func newIssue(_ product: Product) {
        route = .product(product.id)
        productTab = .issues
        focusIssueField = true
    }

    @discardableResult
    func addIssue(_ text: String, to product: Product) -> Bool {
        guard !product.isDemo, let issue = ProductIssues.make(from: text) else { return false }
        update(product.id) { $0.issues = [issue] + ($0.issues ?? []) }
        record("issue.add", product: product)
        return true
    }

    /// Moves items added with `forgedeck issue add` into their products' lists, saves, then deletes the queued files.
    func importIssueInbox() {
        guard loadError == nil else { return }
        let (pending, unreadable) = IssueInbox.pending(store.location)
        guard !pending.isEmpty || !unreadable.isEmpty else { return }
        let outcome = IssueInbox.apply(pending, to: &portfolio)
        if outcome.count > 0 { saveNow() }
        IssueInbox.remove(pending.map(\.url) + unreadable)
        for (id, issues) in outcome.added {
            record("issue.add", product: product(id), detail: "from=cli count=\(issues.count)")
        }
        for entry in outcome.dropped { record("issue.add", detail: "from=cli product=\(entry.productSlug)", outcome: "dropped") }
        if !unreadable.isEmpty { record("issue.add", detail: "from=cli unreadable=\(unreadable.count)", outcome: "failed") }
        guard outcome.count > 0 else { return }
        let names = outcome.added.keys.compactMap { product($0)?.name }.sorted()
        let first = outcome.added.values.first?.first?.title ?? ""
        show(outcome.count == 1 ? "Added \u{201C}\(first)\u{201D} to \(names.first ?? "")'s Issues from the command line."
                                : "Added \(outcome.count) items from the command line to \(ListFormatter.localizedString(byJoining: names)).")
    }

    /// Checks the issue, memory, and plan inbox folders every two seconds: one stat, and a read only when it changed.
    func watchIssueInbox() {
        Task { [weak self] in
            var last: Date?
            var lastMemory: Date?
            var lastPlans: Date?
            while !Task.isCancelled {
                guard let self else { return }
                let stamp = IssueInbox.stamp(self.store.location)
                if stamp != last {
                    last = stamp
                    if stamp != nil { self.importIssueInbox() }
                    last = IssueInbox.stamp(self.store.location)
                }
                // `forgedeck memory` changes share the loop: one more stat.
                let memoryStamp = MemoryInbox.stamp(self.store.location)
                if memoryStamp != lastMemory {
                    if memoryStamp != nil { self.importMemoryInbox() }
                    lastMemory = MemoryInbox.stamp(self.store.location)
                }
                // `forgedeck plan add` too.
                let planStamp = PlanInbox.stamp(self.store.location)
                if planStamp != lastPlans {
                    if planStamp != nil { self.importPlanInbox() }
                    lastPlans = PlanInbox.stamp(self.store.location)
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Brings a GitHub issue into the product's list, linked back to it, so the agent buttons work on it.
    @discardableResult
    func addGitHubIssue(_ item: ProductIssues.GitHubItem, to product: Product) -> ProductIssue? {
        guard !product.isDemo else { show("\(product.name) is a demo product. Its issues are a fixture.", isError: true); return nil }
        let current = self.product(product.id) ?? product
        guard !ProductIssues.isLinked(item, in: current.issues ?? []) else { return nil }
        let issue = ProductIssues.imported(item)
        update(product.id) { $0.issues = [issue] + ($0.issues ?? []) }
        record("issue.github.add", product: product, detail: "repo=\(item.repositoryName) number=\(item.issue.number)")
        return issue
    }

    /// The checked items, with checked GitHub issues added to the list first so the agent can report them done.
    func pickedIssues(_ local: [ProductIssue], github: [ProductIssues.GitHubItem], in product: Product) -> [ProductIssue] {
        let added = github.compactMap { addGitHubIssue($0, to: product) }
        selectedIssues = []
        selectedGitHubIssues = []
        return local + added
    }

    /// Adds the GitHub issue to the list and starts the agent on it.
    func implementGitHubIssue(_ item: ProductIssues.GitHubItem, in product: Product) {
        guard let issue = addGitHubIssue(item, to: product), let current = self.product(product.id) else { return }
        implementIssue(issue, in: current)
    }

    func updateIssue(_ id: UUID, in product: Product, _ change: (inout ProductIssue) -> Void) {
        update(product.id) { product in
            guard let index = product.issues?.firstIndex(where: { $0.id == id }) else { return }
            change(&product.issues![index])
        }
    }

    func setIssueDone(_ issue: ProductIssue, _ done: Bool, in product: Product) {
        setIssuesDone([issue.id], done, in: product)
    }

    /// Moves the items an agent reported finished to Done, with a note saying which agent and what it did.
    func applyIssueReports(_ reports: [IssueReports.Report], to productID: UUID) {
        guard !reports.isEmpty else { return }
        applyPlanProgress(reports, to: productID)
        guard let product = product(productID), !product.isDemo, let issues = product.issues else { return }
        let result = IssueReports.apply(reports, to: issues)
        guard !result.closed.isEmpty else { return }
        update(productID) { $0.issues = result.issues }
        let agent = AgentCatalog.name(result.closed[0].doneBy ?? portfolio.agentProgram(for: product))
        record("issue.done", product: product, detail: "count=\(result.closed.count) by=agent")
        show((result.closed.count == 1
             ? "\(agent) finished \u{201C}\(result.closed[0].title)\u{201D}. Moved to Done in \(product.name)."
             : "\(agent) finished \(result.closed.count) issues. Moved to Done in \(product.name).")
             + gitHubHint(result.closed))
    }

    /// A line for the done toast when some of the items are GitHub issues, which stay open until closed.
    func gitHubHint(_ issues: [ProductIssue]) -> String {
        let count = issues.filter { $0.githubNumber != nil }.count
        return count == 0 ? "" : " \(count == 1 ? "Its GitHub issue stays" : "\(count) GitHub issues stay") open until you close \(count == 1 ? "it" : "them") from the Done list."
    }

    /// Removes it from this Mac. A GitHub issue made from it stays on GitHub.
    func deleteIssue(_ issue: ProductIssue, from product: Product) {
        update(product.id) { $0.issues?.removeAll { $0.id == issue.id } }
        record("issue.delete", product: product, detail: issue.githubNumber.map { "github=#\($0)" } ?? "")
        show(issue.githubNumber == nil ? "Deleted \u{201C}\(issue.title)\u{201D}." : "Deleted \u{201C}\(issue.title)\u{201D} here. Issue #\(issue.githubNumber!) stays on GitHub.")
    }

    /// Opens the agent in the product's folder with the item as its first message.
    func implementIssue(_ issue: ProductIssue, in product: Product) { implementIssues([issue], in: product) }

    /// One agent session for the selected items: it asks about all of them first, then does them in turn.
    func implementIssues(_ issues: [ProductIssue], in product: Product) {
        guard !issues.isEmpty, let checkout = checkout(for: product) else { return }
        let program = portfolio.agentProgram(for: product)
        let first = issues[0].title
        let title = issues.count > 1 ? "\(issues.count) issues" : (first.count > 32 ? String(first.prefix(31)) + "…" : first)
        startSetupAgent(product, checkout: checkout, prompt: ProductIssues.prompt(for: issues, product: product), title: title, audit: "issue.implement")
        let ids = Set(issues.map(\.id))
        update(product.id) { product in
            for index in (product.issues ?? []).indices where ids.contains(product.issues![index].id) {
                product.issues![index].startedAt = .now
                product.issues![index].startedWith = program
            }
        }
    }

    func setIssuesDone(_ ids: Set<UUID>, _ done: Bool, in product: Product) {
        update(product.id) { product in
            for index in (product.issues ?? []).indices where ids.contains(product.issues![index].id) {
                product.issues![index].isDone = done
                product.issues![index].doneAt = done ? .now : nil
                product.issues![index].doneBy = nil
                product.issues![index].doneSummary = nil
                if !done { product.issues![index].reopenedAt = .now }
            }
        }
        record(done ? "issue.done" : "issue.reopen", product: product, detail: "count=\(ids.count)")
    }

    /// Asks once, naming how many, then removes them from this Mac. GitHub issues made from them stay on GitHub.
    func deleteIssues(_ issues: [ProductIssue], from product: Product, then done: @escaping @MainActor () -> Void = {}) {
        guard !issues.isEmpty else { return }
        if issues.count == 1 { deleteIssue(issues[0], from: product); return done() }
        let onGitHub = issues.filter { $0.githubNumber != nil }.count
        sheet = .confirm(ConfirmRequest(
            title: "Delete \(issues.count) issues?",
            message: "Removes them from \(product.name)'s list on this Mac."
                + (onGitHub > 0 ? " \(onGitHub) of them are on GitHub too; those GitHub issues stay open." : ""),
            confirmLabel: "Delete", icon: .trash,
            action: { [weak self] in
                guard let self else { return }
                let ids = Set(issues.map(\.id))
                self.update(product.id) { $0.issues?.removeAll { ids.contains($0.id) } }
                self.record("issue.delete", product: product, detail: "count=\(ids.count)")
                self.show("Deleted \(ids.count) issues.")
                done()
            }))
    }

    func setIssuesToGitHub(_ on: Bool, for product: Product) {
        update(product.id) { $0.issuesToGitHub = on ? true : nil }
        record("issue.github.\(on ? "on" : "off")", product: product)
    }

    /// A remote write, so it asks first with press and hold. Runs `gh issue create` with the person's own gh login.
    func copyIssueToGitHub(_ issue: ProductIssue, in product: Product) {
        guard !product.isDemo else { return show("\(product.name) is a demo product. Nothing goes to GitHub.", isError: true) }
        guard product.issuesToGitHub == true, let repo = ProductIssues.repository(product) else {
            return show("Turn on Add to GitHub in \(product.name)'s Issues tab, with a GitHub repository linked.", isError: true)
        }
        guard ExecutableLocator.find("gh") != nil else {
            return show("The GitHub CLI (gh) is not installed. Install it and run gh auth login, then try again.", isError: true)
        }
        sheet = .confirm(ConfirmRequest(
            title: "Add to GitHub?",
            message: "Creates a public record: a new issue in \(repo.owner)/\(repo.name) with this title and notes, as your GitHub account.",
            checks: [.init(label: "Repository", meta: "\(repo.owner)/\(repo.name)", ok: true),
                     .init(label: "Title", meta: issue.title, ok: true),
                     .init(label: "Notes", meta: issue.notes.isEmpty ? "none" : "\(issue.notes.count) characters, secrets redacted", ok: true)],
            footnote: "Uses gh issue create with your gh login. ForgeDeck's own GitHub token stays read-only.",
            confirmLabel: "Add Issue", requiresHold: true, icon: .branch,
            action: { [weak self] in await self?.createGitHubIssue(issue, in: product, repo: repo) }))
    }

    private func createGitHubIssue(_ issue: ProductIssue, in product: Product, repo: Repository) async {
        guard let gh = ExecutableLocator.find("gh") else { return }
        let arguments = ProductIssues.githubCreateArguments(issue, repository: repo)
        let result = try? await SystemProcessRunner().run(ProcessRequest(executable: gh, arguments: arguments, workingDirectory: agentHomeURL,
                                                                         timeout: 60, stdin: Data()))
        guard let result, result.ok, let created = ProductIssues.createdIssue(fromOutput: result.stdout, repository: repo) else {
            let text = ((result?.stderr ?? "") + "\n" + (result?.stdout ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = text.split(separator: "\n").first.map(String.init) ?? "gh did not finish"
            record("issue.github", product: product, detail: "repo=\(repo.owner)/\(repo.name)", outcome: "failed")
            return show("Could not add it to GitHub: \(reason)", isError: true)
        }
        updateIssue(issue.id, in: product) {
            $0.githubNumber = created.number
            $0.githubURL = created.url
        }
        record("issue.github", product: product, detail: "repo=\(repo.owner)/\(repo.name) number=\(created.number)")
        show("Added as issue #\(created.number) in \(repo.owner)/\(repo.name).")
    }

    /// Done items whose GitHub issue is still open. A remote write, so it asks first with press and hold,
    /// then runs `gh issue close` for each with the person's own gh login and the done note as the comment.
    func closeOnGitHub(_ issues: [ProductIssue], in product: Product) {
        guard !product.isDemo else { return show("\(product.name) is a demo product. Nothing goes to GitHub.", isError: true) }
        let closable = issues.filter { ProductIssues.githubCloseArguments($0, product: product) != nil }
        guard !closable.isEmpty else { return }
        guard ExecutableLocator.find("gh") != nil else {
            return show("The GitHub CLI (gh) is not installed. Install it and run gh auth login, then try again.", isError: true)
        }
        let numbers = closable.compactMap(\.githubNumber).map { "#\($0)" }
        sheet = .confirm(ConfirmRequest(
            title: closable.count == 1 ? "Close issue \(numbers[0]) on GitHub?" : "Close \(closable.count) issues on GitHub?",
            message: "Closes them as completed, as your GitHub account, with each item's done note as a comment. They are done in \(product.name) on this Mac.",
            checks: [.init(label: "Issues", meta: numbers.count > 12 ? numbers.prefix(12).joined(separator: " ") + " …" : numbers.joined(separator: " "), ok: true)],
            footnote: "Uses gh issue close with your gh login. ForgeDeck's own GitHub token stays read-only.",
            confirmLabel: closable.count == 1 ? "Close Issue" : "Close \(closable.count) Issues", requiresHold: true, icon: .branch,
            action: { [weak self] in await self?.runGitHubClose(closable, in: product) }))
    }

    private func runGitHubClose(_ issues: [ProductIssue], in product: Product) async {
        guard let gh = ExecutableLocator.find("gh") else { return }
        var closed = 0
        var failure: String?
        for issue in issues {
            guard let arguments = ProductIssues.githubCloseArguments(issue, product: product) else { continue }
            let result = try? await SystemProcessRunner().run(ProcessRequest(executable: gh, arguments: arguments, workingDirectory: agentHomeURL,
                                                                             timeout: 60, stdin: Data()))
            if let result, result.ok {
                closed += 1
            } else if failure == nil {
                let text = ((result?.stderr ?? "") + "\n" + (result?.stdout ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                failure = text.split(separator: "\n").first.map(String.init) ?? "gh did not finish"
            }
        }
        record("issue.github.close", product: product, detail: "count=\(closed) failed=\(issues.count - closed)", outcome: failure == nil ? "ok" : "failed")
        if let current = self.product(product.id) { await refresh(current, announce: false) }
        if let failure {
            show("Closed \(closed) of \(issues.count) on GitHub. \(failure)", isError: true)
        } else {
            show(closed == 1 ? "Closed issue #\(issues[0].githubNumber ?? 0) on GitHub." : "Closed \(closed) issues on GitHub.")
        }
    }
}

struct IssuesTab: View {
    @Environment(AppModel.self) private var model
    let product: Product
    /// Inside the Work tab: titled Backlog, and the plans are shown by the Work tab instead.
    var embedded = false
    /// The row under the pointer: its Plan and Implement buttons show only there (or when selected), so the list
    /// reads as a list. Both are also in each row's More menu.
    @State private var hovered: UUID?
    private var draft: String { model.issueDrafts[product.id] ?? "" }
    private var draftBinding: Binding<String> {
        Binding(get: { model.issueDrafts[product.id] ?? "" }, set: { model.issueDrafts[product.id] = $0 })
    }
    /// Snapshot mode only: open on the Done list.
    static var startsOnDone = false
    @State private var showDone = IssuesTab.startsOnDone
    @State private var editingID: UUID?
    @State private var editTitle = ""
    @State private var editNotes = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        let all = ProductIssues.sorted(product.issues ?? [])
        let open = all.filter { !$0.isDone }
        let done = all.filter(\.isDone)
        let shown = showDone ? done : open
        let github = ProductIssues.githubIssues(product, cache: model.cache)
        let agent = AgentCatalog.name(model.portfolio.agentProgram(for: product))
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(title: embedded ? "Backlog" : "Issues",
                           subtitle: embedded ? "What to build next. \(agent) asks about an item before it starts." : "A to-do list for \(product.name). \(agent) asks about an item before it starts, and moves it to Done when it finishes.") {
                    if product.isDemo { DemoBadge() }
                    SegmentedPill(options: [(false, "Open \(open.count + github.count)"), (true, "Done \(done.count)")], selection: $showDone, compact: true)
                }
                .padding(Space.lg)
                HStack(spacing: Space.sm) {
                    KitField(placeholder: "Add an issue. A short note is enough.", text: draftBinding, icon: .plus)
                        .focused($addFocused)
                        .onSubmit(add)
                    Button("Add") { add() }.buttonStyle(.kit(.secondary, compact: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || product.isDemo)
                    Button("Plan with \(agent)") {
                        model.planFeature(draft, in: product)
                        model.issueDrafts[product.id] = ""
                        showDone = false
                    }
                    .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || product.isDemo || !product.hasLocal)
                    .help("Type a feature, then ask \(agent) for a step-by-step plan. You review it here before anything changes.")
                    IconButton(.notePad, label: "Issue Notes: a panel above every app for adding issues while you try \(product.name) (⌃⌥⌘I)") {
                        model.openNotesPanel(for: product)
                    }
                }
                .disabled(product.isDemo)
                .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
                if shown.isEmpty && (showDone || github.isEmpty) {
                    Text(showDone ? "Nothing done yet." : "Nothing open. Add what you want to fix or build; \(agent) asks for the details when you start it.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md).hairlineAbove()
                }
                let stillOpen = ProductIssues.openOnGitHub(product, cache: model.cache)
                if showDone, !stillOpen.isEmpty { closeOnGitHubRow(stillOpen) }
                let plans = (product.plans ?? []).filter { ($0.phase == .done) == showDone }
                if !plans.isEmpty, !embedded { PlanRows(product: product, plans: showDone ? plans.reversed() : plans) }
                if !shown.isEmpty || (!showDone && !github.isEmpty) { bulkBar(shown, github: showDone ? [] : github, agent: agent) }
                ForEach(shown) { issue in
                    if editingID == issue.id { editor(issue) } else { row(issue, agent: agent) }
                }
                if !showDone, !github.isEmpty {
                    githubHeader(github)
                    ForEach(github) { item in githubRow(item, agent: agent) }
                }
            }
            .card()
            githubCard
        }
        .onChange(of: showDone) { model.selectedIssues = []; model.selectedGitHubIssues = [] }
        .onChange(of: model.focusIssueField) { _, wanted in
            if wanted { addFocused = true; model.focusIssueField = false }
        }
    }

    private func closeOnGitHubRow(_ issues: [ProductIssue]) -> some View {
        HStack(spacing: Space.md) {
            Icon(.branch, size: 13).foregroundStyle(Ink.accent)
            Text(issues.count == 1 ? "1 done item is still open on GitHub." : "\(issues.count) done items are still open on GitHub.")
                .kitType(.label, Ink.text2)
            Spacer(minLength: Space.sm)
            Button(issues.count == 1 ? "Close on GitHub…" : "Close \(issues.count) on GitHub…") { model.closeOnGitHub(issues, in: product) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .disabled(product.isDemo)
                .help("Closes their GitHub issues as completed, with each done note as a comment. Asks first.")
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .hairlineAbove()
    }

    private func add() {
        if model.addIssue(draft, to: product) {
            model.issueDrafts[product.id] = ""
            showDone = false
        }
    }

    private func row(_ issue: ProductIssue, agent: String) -> some View {
        HStack(alignment: .top, spacing: Space.md) {
            Toggle(isOn: Binding(get: { model.selectedIssues.contains(issue.id) },
                                 set: { on in if on { model.selectedIssues.insert(issue.id) } else { model.selectedIssues.remove(issue.id) } })) { EmptyView() }
                .toggleStyle(.checkbox).labelsHidden().disabled(product.isDemo)
                .accessibilityLabel("Select \(issue.title)")
                .help("Select, for the actions above the list")
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title).kitType(.labelMedium, issue.isDone ? Ink.text3 : Ink.text).strikethrough(issue.isDone, color: Ink.text3)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = issue.doneSummary, issue.isDone {
                    Text(summary).kitType(.meta, Ink.text2).lineLimit(2)
                } else if !issue.notes.isEmpty { Text(issue.notes).kitType(.meta, Ink.text2).lineLimit(2) }
                Text(meta(issue)).kitType(.meta, Ink.text3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if !product.isDemo { startEditing(issue) } }
            if let number = issue.githubNumber {
                Button("#\(number)") { if let url = issue.githubURL { model.openLink(url) } }
                    .buttonStyle(.kit(.link)).help("Open issue #\(number) on GitHub")
            }
            if !issue.isDone, hovered == issue.id || model.selectedIssues.contains(issue.id) || !embedded {
                Button("Plan") { model.planFeature(issue.notes.isEmpty ? issue.title : issue.title + "\n" + issue.notes, issue: issue, in: product) }
                    .buttonStyle(.kit(.ghost, compact: true)).fixedSize()
                    .disabled(product.isDemo || !product.hasLocal)
                    .help("Ask \(agent) for a step-by-step plan for this item. You tick the steps to do here, then execute it.")
                Button("Implement with \(agent)") { model.implementIssue(issue, in: product) }
                    .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                    .disabled(product.isDemo || !product.hasLocal)
                    .help("Opens \(agent) in \(product.name) with this item. It reads the code and asks you about it before it changes anything.")
            }
            Menu {
                if !issue.isDone {
                    Button("Plan with \(agent)") { model.planFeature(issue.notes.isEmpty ? issue.title : issue.title + "\n" + issue.notes, issue: issue, in: product) }
                        .disabled(!product.hasLocal)
                    Button("Implement with \(agent)") { model.implementIssue(issue, in: product) }.disabled(!product.hasLocal)
                    Divider()
                }
                Button("Edit") { startEditing(issue) }
                if product.issuesToGitHub == true, issue.githubNumber == nil {
                    Button("Add to GitHub…") { model.copyIssueToGitHub(issue, in: product) }
                }
                Button(issue.isDone ? "Mark Open" : "Mark Done") { model.setIssueDone(issue, !issue.isDone, in: product) }
                Divider()
                Button("Delete", role: .destructive) { model.deleteIssue(issue, from: product) }
            } label: { Icon(.more, size: 13) }
                .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                .disabled(product.isDemo)
                .help("More for this item").accessibilityLabel("More for \(issue.title)")
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = issue.id } else if hovered == issue.id { hovered = nil }
        }
        .hairlineAbove()
    }

    /// Select all, and what to do with the selection. The actions show only once something is selected.
    /// GitHub issues in the Open list count too: acting on them adds them to the list first.
    private func bulkBar(_ shown: [ProductIssue], github: [ProductIssues.GitHubItem], agent: String) -> some View {
        let picked = shown.filter { model.selectedIssues.contains($0.id) }
        let pickedGitHub = github.filter { model.selectedGitHubIssues.contains($0.id) }
        let count = picked.count + pickedGitHub.count
        let total = shown.count + github.count
        let all = count > 0 && count == total
        return HStack(spacing: Space.md) {
            Toggle(isOn: Binding(get: { all }, set: { on in
                model.selectedIssues = on ? Set(shown.map(\.id)) : []
                model.selectedGitHubIssues = on ? Set(github.map(\.id)) : []
            })) {
                Text(count == 0 ? "Select all" : "\(count) selected").kitType(.label, count == 0 ? Ink.text3 : Ink.text)
            }
            .toggleStyle(.checkbox).disabled(product.isDemo)
            .help(all ? "Clear the selection" : "Select every item in this list\(github.isEmpty ? "" : ", GitHub issues included")")
            Spacer(minLength: Space.sm)
            if count > 0 {
                if !showDone {
                    Button("Plan with \(agent)") {
                        model.planIssues(model.pickedIssues(picked, github: pickedGitHub, in: product), in: product)
                    }
                    .buttonStyle(.kit(.ghost, compact: true)).fixedSize()
                    .disabled(product.isDemo || !product.hasLocal)
                    .help(count == 1 ? "Ask \(agent) for a step-by-step plan for this item. You review it here before anything changes."
                          : "Ask \(agent) for one step-by-step plan that covers the \(count) selected items. You review it here before anything changes.")
                    Button("Implement with \(agent)") {
                        model.implementIssues(model.pickedIssues(picked, github: pickedGitHub, in: product), in: product)
                    }
                    .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                    .disabled(product.isDemo || !product.hasLocal)
                    .help("One \(agent) session for the \(count) selected item\(count == 1 ? "" : "s"). It asks about them first, then does them one at a time.")
                }
                if !picked.isEmpty {
                    Button(showDone ? "Reopen" : "Mark Done") {
                        model.setIssuesDone(Set(picked.map(\.id)), !showDone, in: product)
                        model.selectedIssues = []
                    }
                    .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                    .help(showDone ? "Move the selected items back to Open" : "Move the selected items to Done. GitHub issues stay open on GitHub.")
                    Button(picked.count == 1 ? "Delete" : "Delete…") { model.deleteIssues(picked, from: product) { model.selectedIssues = [] } }
                        .buttonStyle(.kit(.ghost, compact: true)).fixedSize()
                        .help("Remove the selected items from this Mac. Issues on GitHub stay there.")
                }
            }
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .frame(minHeight: 40)
        .hairlineAbove()
    }

    private func meta(_ issue: ProductIssue) -> String {
        var parts = ["Added \(issue.createdAt.formatted(.relative(presentation: .named)))"]
        if let done = issue.doneAt, issue.isDone {
            let by = issue.doneBy.map { " by \(AgentCatalog.name($0))" } ?? ""
            parts.append("done\(by) \(done.formatted(.relative(presentation: .named)))")
        }
        if !issue.isDone, let plan = model.openPlan(for: issue, in: product) {
            parts.append("plan \(model.phaseText(plan, in: product))")
        }
        if let started = issue.startedAt, !issue.isDone {
            parts.append("started with \(AgentCatalog.name(issue.startedWith ?? "")) \(started.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }

    private func startEditing(_ issue: ProductIssue) {
        editTitle = issue.title
        editNotes = issue.notes
        editingID = issue.id
    }

    private func editor(_ issue: ProductIssue) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            KitField(placeholder: "Title", text: $editTitle)
            TextEditor(text: $editNotes).font(KitType.body.font).scrollContentBackground(.hidden).padding(Space.xs)
                .frame(height: 88).background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius))
                .overlay(alignment: .topLeading) {
                    if editNotes.isEmpty {
                        Text("Notes: what you saw, where, what done looks like. Optional; the agent asks for what is missing.")
                            .kitType(.label, Ink.text3).padding(Space.sm).allowsHitTesting(false)
                    }
                }
            HStack {
                Spacer()
                Button("Cancel") { editingID = nil }.buttonStyle(.kit(.ghost, compact: true)).keyboardShortcut(.cancelAction)
                Button("Save") {
                    let title = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return }
                    model.updateIssue(issue.id, in: product) {
                        $0.title = String(title.prefix(ProductIssues.maxTitle))
                        $0.notes = String(editNotes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ProductIssues.maxNotes))
                    }
                    editingID = nil
                }
                .buttonStyle(.kit(.secondary, compact: true))
                .disabled(editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Space.lg)
        .hairlineAbove()
    }

    private func githubHeader(_ items: [ProductIssues.GitHubItem]) -> some View {
        let repos = Set(items.map(\.repositoryName)).sorted()
        let checked = ProductIssues.githubCheckedAt(product, cache: model.cache)
        return HStack(spacing: Space.sm) {
            Icon(.branch, size: 12).foregroundStyle(Ink.text3)
            Text("On GitHub").kitType(.labelMedium)
            Text("\(items.count) open in \(repos.joined(separator: ", ")), not in this list yet").kitType(.meta, Ink.text3).lineLimit(1)
            Spacer(minLength: Space.sm)
            if let checked { Text("read \(RelativeTime.short(checked, now: max(model.now, checked)))").kitType(.meta, Ink.text3) }
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
        .frame(minHeight: 40)
        .background(Ink.chip.opacity(0.5))
        .hairlineAbove()
        .help("Open issues GitHub listed for this product's repositories at the last refresh. Add one to the list to plan or implement it here.")
    }

    private func githubRow(_ item: ProductIssues.GitHubItem, agent: String) -> some View {
        let issue = item.issue
        var meta = ["#\(issue.number) by \(issue.author.isEmpty ? "someone" : issue.author)", "updated \(issue.updatedAt.formatted(.relative(presentation: .named)))"]
        if issue.comments > 0 { meta.append("\(issue.comments) comment\(issue.comments == 1 ? "" : "s")") }
        return HStack(alignment: .top, spacing: Space.md) {
            Toggle(isOn: Binding(get: { model.selectedGitHubIssues.contains(item.id) },
                                 set: { on in if on { model.selectedGitHubIssues.insert(item.id) } else { model.selectedGitHubIssues.remove(item.id) } })) { EmptyView() }
                .toggleStyle(.checkbox).labelsHidden().disabled(product.isDemo)
                .accessibilityLabel("Select GitHub issue \(issue.title)")
                .help("Select, for the actions above the list. Acting on it adds it to this list first.")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(issue.title).kitType(.labelMedium).fixedSize(horizontal: false, vertical: true)
                    TagBadge("GitHub", tone: .accent)
                    ForEach(issue.labels.prefix(3), id: \.self) { TagBadge($0) }
                    if product.isDemo { DemoBadge() }
                }
                if !issue.body.isEmpty { Text(issue.body).kitType(.meta, Ink.text2).lineLimit(2) }
                Text(meta.joined(separator: " · ")).kitType(.meta, Ink.text3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("#\(issue.number)") { model.openLink(issue.url) }
                .buttonStyle(.kit(.link)).disabled(issue.url.isEmpty).help("Open issue #\(issue.number) on GitHub")
            Button("Add to List") { model.addGitHubIssue(item, to: product) }
                .buttonStyle(.kit(.ghost, compact: true)).fixedSize().disabled(product.isDemo)
                .help("Adds it to \(product.name)'s list, linked to the GitHub issue, so you can plan it or hand it to \(agent)")
            Button("Implement with \(agent)") { model.implementGitHubIssue(item, in: product) }
                .buttonStyle(.kit(.secondary, compact: true)).fixedSize()
                .disabled(product.isDemo || !product.hasLocal)
                .help("Adds it to the list and opens \(agent) in \(product.name) with it. It reads the code and asks you about it first.")
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .hairlineAbove()
    }

    private var githubCard: some View {
        let repo = ProductIssues.repository(product)
        return HStack(alignment: .top, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add to GitHub").kitType(.labelMedium)
                Text(repo.map { "Off: issues stay on this Mac. On: each item's menu can add it as an issue in \($0.owner)/\($0.name), using your gh login, after you confirm." }
                     ?? "Link a GitHub repository in Connections to add items to it as issues.")
                    .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.sm)
            Toggle("Add to GitHub", isOn: Binding(get: { product.issuesToGitHub == true }, set: { model.setIssuesToGitHub($0, for: product) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .disabled(repo == nil || product.isDemo)
        }
        .padding(Space.lg)
        .card()
    }
}
