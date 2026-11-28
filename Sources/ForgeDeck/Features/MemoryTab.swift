import ForgeDeckKit
import SwiftUI

// The Memory tab: rules and key facts per product. Every agent session ForgeDeck starts reads them in its prompt,
// and adds, edits, or removes items through .forgedeck/memory.json or `forgedeck memory`, which land here within seconds.
// Optimize starts the agent with a prompt to tidy the list; items it removes can be restored for the rest of the run.
// The person adds, edits, and deletes items; nothing here leaves this Mac.

extension AppModel {
    /// Shows the product's Memory tab with the cursor in the add field.
    func newMemory(_ product: Product) {
        route = .product(product.id)
        productTab = .memory
        focusMemoryField = true
    }

    @discardableResult
    func addMemory(_ text: String, kind: MemoryNote.Kind, to product: Product) -> Bool {
        guard !product.isDemo, let note = ProductMemory.make(text, kind: kind) else { return false }
        let current = self.product(product.id)?.memory ?? []
        guard !ProductMemory.contains(note.text, in: current) else {
            show("\(product.name)'s memory already has that.", isError: true)
            return false
        }
        guard current.count < ProductMemory.maxItems else {
            show("\(product.name)'s memory is full (\(ProductMemory.maxItems) items). Delete some first.", isError: true)
            return false
        }
        update(product.id) { $0.memory = ($0.memory ?? []) + [note] }
        record("memory.add", product: product, detail: "kind=\(kind.rawValue) by=person")
        rewriteContext(product)
        return true
    }

    func updateMemory(_ id: UUID, in product: Product, _ change: (inout MemoryNote) -> Void) {
        update(product.id) { product in
            guard let index = product.memory?.firstIndex(where: { $0.id == id }) else { return }
            change(&product.memory![index])
        }
        record("memory.edit", product: product)
        rewriteContext(product)
    }

    func deleteMemory(_ note: MemoryNote, from product: Product) {
        update(product.id) { $0.memory?.removeAll { $0.id == note.id } }
        record("memory.delete", product: product, detail: "kind=\(note.kind.rawValue)")
        rewriteContext(product)
        show("Deleted from \(product.name)'s memory.")
    }

    /// Applies one change from an agent's file or the command line, saves, and keeps what it removed for Restore.
    @discardableResult
    func applyMemoryChange(_ change: ProductMemory.Change, to productID: UUID, by agent: String?, from source: String) -> ProductMemory.Outcome? {
        guard !change.isEmpty, let product = product(productID), !product.isDemo else { return nil }
        let outcome = ProductMemory.apply(change, to: product.memory ?? [], by: agent)
        if outcome.changed {
            update(productID) { $0.memory = outcome.notes }
            if !outcome.removed.isEmpty {
                memoryRemoved[productID] = Array((outcome.removed + (memoryRemoved[productID] ?? [])).prefix(ProductMemory.maxItems))
            }
            record("memory.change", product: product,
                   detail: "from=\(source) removed=\(outcome.removed.count) edited=\(outcome.edited.count) added=\(outcome.added.count)")
            rewriteContext(product)
        }
        if !outcome.unknownIDs.isEmpty {
            record("memory.change", product: product, detail: "from=\(source) unknownIDs=\(outcome.unknownIDs.count)", outcome: "partial")
        }
        return outcome
    }

    /// Moves what an agent wrote in .forgedeck/memory.json into the memory, then empties the file.
    func applyMemoryFiles(_ inboxes: [ProductMemory.Inbox], to productID: UUID) {
        let inboxes = inboxes.filter { !$0.change.isEmpty }
        guard !inboxes.isEmpty, let product = product(productID), !product.isDemo else { return }
        let program = portfolio.agentProgram(for: product)
        let change = inboxes.map(\.change).reduce(ProductMemory.Change(), +)
        let result = applyMemoryChange(change, to: productID, by: program, from: "agent")
        for inbox in inboxes { ProductMemory.empty(inbox) }
        guard let result else { return }
        announce(result, product: product, who: AgentCatalog.name(program))
    }

    /// Applies changes queued by `forgedeck memory add|edit|remove|merge|apply`, then deletes the queued files.
    func importMemoryInbox() {
        guard loadError == nil else { return }
        let (pending, unreadable) = MemoryInbox.pending(store.location)
        guard !pending.isEmpty || !unreadable.isEmpty else { return }
        for item in pending {
            guard let index = MemoryInbox.productIndex(item.entry, in: portfolio) else {
                record("memory.change", detail: "from=cli product=\(item.entry.productSlug)", outcome: "dropped")
                continue
            }
            let product = portfolio.products[index]
            if let result = applyMemoryChange(item.entry.change, to: product.id, by: nil, from: "cli") {
                announce(result, product: product, who: "The command line")
            }
        }
        saveNow()
        MemoryInbox.remove(pending.map(\.url) + unreadable)
        if !unreadable.isEmpty { record("memory.change", detail: "from=cli unreadable=\(unreadable.count)", outcome: "failed") }
    }

    private func announce(_ result: ProductMemory.Outcome, product: Product, who: String) {
        if result.leftOut > 0 {
            show("\(product.name)'s memory is full, so \(result.leftOut) item\(result.leftOut == 1 ? "" : "s") from \(who) were left out. Optimize or delete some in Memory.", isError: true)
        } else if result.added.count == 1, result.removed.isEmpty, result.edited.isEmpty {
            show("\(who) added to \(product.name)'s memory: \u{201C}\(result.added[0].text.prefix(60))\u{201D}")
        } else if result.changed {
            show("\(who) changed \(product.name)'s memory: \(result.summary)." + (result.removed.isEmpty ? "" : " Restore removed items in Memory."))
        }
    }

    /// Puts back an item an agent or the command line removed this session.
    func restoreMemory(_ note: MemoryNote, to product: Product) {
        memoryRemoved[product.id]?.removeAll { $0.id == note.id }
        let current = self.product(product.id)?.memory ?? []
        guard !current.contains(where: { $0.id == note.id }), !ProductMemory.contains(note.text, in: current) else { return }
        guard current.count < ProductMemory.maxItems else {
            return show("\(product.name)'s memory is full (\(ProductMemory.maxItems) items). Delete some first.", isError: true)
        }
        update(product.id) { $0.memory = ($0.memory ?? []) + [note] }
        record("memory.restore", product: product, detail: "kind=\(note.kind.rawValue)")
        rewriteContext(product)
        show("Restored to \(product.name)'s memory.")
    }

    /// Starts the agent with a prompt to merge, reword, and remove items. Its changes arrive through .forgedeck/memory.json.
    func optimizeMemory(_ product: Product) {
        guard !product.isDemo else { return show("\(product.name) is a demo product. Its memory is a fixture.", isError: true) }
        guard let current = self.product(product.id), ProductMemory.count(current) >= 2 else {
            return show("\(product.name)'s memory needs at least two items to optimize.", isError: true)
        }
        guard let checkout = checkout(for: current) else { return }
        startSetupAgent(current, checkout: checkout, prompt: ProductMemory.optimizePrompt(current), title: "Optimize Memory", audit: "memory.optimize")
    }
}

struct MemoryTab: View {
    @Environment(AppModel.self) private var model
    let product: Product
    @State private var draft = ""
    @State private var kind = MemoryNote.Kind.rule
    @State private var editingID: UUID?
    @State private var editText = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        let notes = ProductMemory.sorted(product.memory ?? [])
        let agent = AgentCatalog.name(model.portfolio.agentProgram(for: product))
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(title: "Memory", subtitle: "Rules and key facts for \(product.name). Every \(agent) session started from \(Brand.name) reads them first, and adds what it learns.") {
                    if product.isDemo { DemoBadge() }
                    Button {
                        model.optimizeMemory(product)
                    } label: {
                        HStack(spacing: Space.xs) { Icon(.sparkle, size: 11); Text("Optimize") }
                    }
                    .buttonStyle(.kit(.secondary, compact: true))
                    .disabled(product.isDemo || notes.count < 2)
                    .help("Start \(agent) to merge repeats, reword vague items, and remove what is out of date. You can restore anything it removes.")
                }
                .padding(Space.lg)
                HStack(spacing: Space.sm) {
                    SegmentedPill(options: MemoryNote.Kind.allCases.map { ($0, $0.title) }, selection: $kind, compact: true)
                        .fixedSize()
                        .help("Rule: something to always or never do. Note: a fact worth knowing.")
                    KitField(placeholder: kind == .rule ? "Always or never… One sentence." : "A key fact: where something lives, a decision and why.",
                             text: $draft, icon: .plus)
                        .focused($addFocused)
                        .onSubmit(add)
                    Button("Add") { add() }.buttonStyle(.kit(.secondary, compact: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || product.isDemo)
                }
                .disabled(product.isDemo)
                .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
                if notes.isEmpty {
                    Text("Nothing saved yet. Add a rule you keep repeating, or let \(agent) add what it learns while it works.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md).hairlineAbove()
                }
                ForEach(notes) { note in
                    if editingID == note.id { editor(note) } else { row(note) }
                }
            }
            .card()
            let removed = model.memoryRemoved[product.id] ?? []
            if !removed.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    CardHeader(title: "Removed Recently", subtitle: "Removed by \(agent) or the command line since \(Brand.name) opened. Restore puts an item back.") {
                        Button("Clear") { model.memoryRemoved[product.id] = nil }.buttonStyle(.kit(.ghost, compact: true))
                    }
                    .padding(Space.lg)
                    ForEach(removed) { note in
                        HStack(alignment: .top, spacing: Space.md) {
                            TagBadge(note.kind.title, tone: .muted)
                                .frame(width: 44, alignment: .leading) // grid: ok fixed badge column so the text lines up
                            Text(note.text).kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Restore") { model.restoreMemory(note, to: product) }.buttonStyle(.kit(.link))
                        }
                        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
                        .hairlineAbove()
                    }
                }
                .card()
            }
            Text("Agents add, edit, and remove items by writing \(ProductMemory.relativePath) in the product's folder, or with \(Brand.cliName) memory. Changes appear here within seconds. "
                 + "\(Brand.name) keeps up to \(ProductMemory.maxItems) items; secrets are removed before anything is saved.")
                .kitType(.meta, Ink.text3).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Space.xs)
        }
        .onChange(of: model.focusMemoryField) { _, wanted in
            if wanted { addFocused = true; model.focusMemoryField = false }
        }
        .onAppear {
            if model.focusMemoryField { addFocused = true; model.focusMemoryField = false }
        }
    }

    private func add() {
        if model.addMemory(draft, kind: kind, to: product) { draft = "" }
    }

    private func row(_ note: MemoryNote) -> some View {
        HStack(alignment: .top, spacing: Space.md) {
            TagBadge(note.kind.title, tone: note.kind == .rule ? .accent : .muted)
                .frame(width: 44, alignment: .leading) // grid: ok fixed badge column so the text lines up
            VStack(alignment: .leading, spacing: 2) {
                Text(note.text).kitType(.labelMedium).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(meta(note)).kitType(.meta, Ink.text3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if !product.isDemo { startEditing(note) } }
            Menu {
                Button("Edit") { startEditing(note) }
                Button(note.kind == .rule ? "Make It a Note" : "Make It a Rule") {
                    model.updateMemory(note.id, in: product) { $0.kind = note.kind == .rule ? .note : .rule }
                }
                Divider()
                Button("Delete", role: .destructive) { model.deleteMemory(note, from: product) }
            } label: { Icon(.more, size: 13) }
                .menuStyle(.button).buttonStyle(.kit(.icon)).menuIndicator(.hidden).fixedSize()
                .disabled(product.isDemo)
                .help("Edit, change, or delete this item").accessibilityLabel("More for this \(note.kind.title.lowercased())")
        }
        .padding(.horizontal, Space.lg).padding(.vertical, Space.md)
        .hairlineAbove()
    }

    private func meta(_ note: MemoryNote) -> String {
        let by = note.addedBy.map { "Added by \(AgentCatalog.name($0))" } ?? "Added by you"
        return "\(by) \(note.createdAt.formatted(.relative(presentation: .named))) · \(ProductMemory.shortID(note))"
    }

    private func startEditing(_ note: MemoryNote) {
        editText = note.text
        editingID = note.id
    }

    private func editor(_ note: MemoryNote) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            KitField(placeholder: "One sentence", text: $editText)
                .onSubmit { save(note) }
            HStack {
                Spacer()
                Button("Cancel") { editingID = nil }.buttonStyle(.kit(.ghost, compact: true)).keyboardShortcut(.cancelAction)
                Button("Save") { save(note) }
                    .buttonStyle(.kit(.secondary, compact: true))
                    .disabled(ProductMemory.clean(editText).isEmpty)
            }
        }
        .padding(Space.lg)
        .hairlineAbove()
    }

    private func save(_ note: MemoryNote) {
        let text = ProductMemory.clean(editText)
        guard !text.isEmpty else { return }
        if text != note.text { model.updateMemory(note.id, in: product) { $0.text = text } }
        editingID = nil
    }
}
