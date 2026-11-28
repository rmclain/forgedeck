import Foundation

// A product's Memory: rules and key facts kept on this Mac, so a new agent session does not start from nothing.
// Every session ForgeDeck starts gets them in its prompt, and CONTEXT.md lists them for sessions that read it.
// When an agent learns something the next session needs, it adds it to `.forgedeck/memory.json` in the folder.
// The same file, or `forgedeck memory`, edits, merges, and removes items by their short id, so an agent can keep the list lean.
// The app applies those changes and empties the file. Items an agent removes can be restored from the Memory tab.

public struct MemoryNote: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Something to always or never do: "Run the tests with make test, not swift test".
        case rule
        /// A fact worth knowing: "Billing webhooks arrive at /api/stripe; the secret is STRIPE_WEBHOOK".
        case note

        public var title: String { self == .rule ? "Rule" : "Note" }
    }

    public var id = UUID()
    public var text: String
    public var kind: Kind
    public var createdAt = Date.now
    /// The agent program that added it. nil when the person did.
    public var addedBy: String?

    public init(id: UUID = UUID(), text: String, kind: Kind = .note, createdAt: Date = .now, addedBy: String? = nil) {
        self.id = id
        self.text = text
        self.kind = kind
        self.createdAt = createdAt
        self.addedBy = addedBy
    }

    enum CodingKeys: String, CodingKey { case id, text, kind, createdAt, addedBy }

    /// An unknown kind from a newer build loads as a note.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decode(String.self, forKey: .text)
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .note
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        addedBy = try c.decodeIfPresent(String.self, forKey: .addedBy)
    }
}

public enum ProductMemory {
    public static let relativePath = ".forgedeck/memory.json"
    public static let maxText = 500
    /// The most items a product keeps. An agent's entries past it are left out, and the person is told.
    public static let maxItems = 100
    /// The most of the prompt memory may take. Rules go in first, then the newest notes; CONTEXT.md has them all.
    public static let maxPromptCharacters = 6_000
    static let maxFileBytes = 64 * 1024
    static let maxFileEntries = 25

    /// A new item from what was typed, or nil when there is nothing to keep. Lines are joined and secrets redacted.
    public static func make(_ text: String, kind: MemoryNote.Kind, addedBy: String? = nil, now: Date = .now) -> MemoryNote? {
        let clean = self.clean(text)
        guard !clean.isEmpty else { return nil }
        return MemoryNote(text: clean, kind: kind, createdAt: now, addedBy: addedBy)
    }

    /// One line, redacted, at most `maxText` characters.
    public static func clean(_ text: String) -> String {
        let joined = Redactor().redact(text).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return String(joined.prefix(maxText))
    }

    /// Rules first, then notes; oldest first in each, so the list reads in the order it was learned.
    public static func sorted(_ notes: [MemoryNote]) -> [MemoryNote] {
        notes.filter { $0.kind == .rule }.sorted { $0.createdAt < $1.createdAt }
            + notes.filter { $0.kind == .note }.sorted { $0.createdAt < $1.createdAt }
    }

    public static func count(_ product: Product) -> Int { product.memory?.count ?? 0 }

    /// Case, spacing, and a final full stop do not make two items different.
    static func key(_ text: String) -> String {
        var words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = words.last, ".!".contains(last) { words.removeLast() }
        return words
    }

    public static func contains(_ text: String, in notes: [MemoryNote]) -> Bool {
        let wanted = key(text)
        return notes.contains { key($0.text) == wanted }
    }

    /// The short id an agent uses to edit or remove an item: the first 8 characters of its UUID.
    public static func shortID(_ note: MemoryNote) -> String { String(note.id.uuidString.prefix(8)).lowercased() }

    /// One item as agents see it: `- Rule [a1b2c3d4]: text`.
    public static func line(_ note: MemoryNote) -> String { "- \(note.kind.title) [\(shortID(note))]: \(note.text)" }

    /// The memory is this full, or more, when the agent is asked to tidy it before adding.
    static let tidyThreshold = maxItems * 3 / 4

    /// What the agent is told when it starts: the memory, where the rest is, and how to change it.
    public static func prompt(_ product: Product) -> String {
        var lines = ["\(Brand.name) memory for \(product.name): rules and key facts earlier sessions and the person saved. Read them before you start."]
        let notes = sorted(product.memory ?? [])
        if notes.isEmpty {
            lines.append("It is empty so far.")
        } else {
            var used = 0
            var shown: [MemoryNote] = []
            // Rules always fit first; notes fill what is left, newest first.
            for note in notes.filter({ $0.kind == .rule }) + notes.filter({ $0.kind == .note }).reversed() {
                guard used + note.text.count <= maxPromptCharacters else { continue }
                used += note.text.count
                shown.append(note)
            }
            let ids = Set(shown.map(\.id))
            lines += notes.filter { ids.contains($0.id) }.map(line)
            if shown.count < notes.count {
                lines.append("\(notes.count - shown.count) more did not fit here. Read them all in the Memory section of the context file, "
                             + "or run `\(Brand.cliName) memory \(product.slug)`.")
            }
            lines.append("Follow the rules unless the person says otherwise in this session. If one is wrong or out of date, fix it as below and tell the person.")
        }
        lines.append(instruction(product, count: notes.count))
        return lines.joined(separator: "\n")
    }

    /// How an agent adds to the memory, and edits, merges, or removes items.
    public static func instruction(_ product: Product, count: Int? = nil) -> String {
        let count = count ?? self.count(product)
        var text = "When you learn something a future session on this product would need and could not quickly find (a rule the person states, "
            + "a decision and its reason, a trap you hit, where something non-obvious lives), save it by writing `\(relativePath)` in this folder: "
            + "{\"add\": [{\"kind\": \"rule\", \"text\": \"One sentence.\"}]}. Kind is rule (always or never do something) or note (a fact). "
            + "The same file changes what is there, by the id in brackets: {\"edit\": [{\"id\": \"a1b2c3d4\", \"text\": \"New wording.\"}], \"remove\": [\"e5f6a7b8\"]}. "
            + "To merge items that overlap, remove them and add the one sentence that replaces them, in one file. "
            + "`\(Brand.cliName) memory \(product.slug) add|edit|remove|merge` does the same from a shell. "
            + "Keep entries already in the file. Only lasting facts: not task progress, nothing the code or README already says plainly, never a secret value. "
            + "Keep the list short: fix or remove what is wrong, repeated, or out of date. Change a rule the person added only when they ask or it is plainly a repeat. "
            + "\(Brand.name) applies the file within seconds and empties it."
        if count >= tidyThreshold {
            text += " The memory has \(count) of \(maxItems) items: merge or remove some before you add more."
        }
        return text
    }

    /// The Memory section of CONTEXT.md: every item, then how to change them.
    public static func contextSection(_ product: Product) -> String {
        let notes = sorted(product.memory ?? [])
        var text = "## Memory\n\nRules and key facts saved for \(product.name) by the person and earlier sessions. Read them before you start."
        if notes.isEmpty {
            text += " None saved yet."
        } else {
            text += "\n\n" + notes.map(line).joined(separator: "\n")
        }
        return text + "\n\n" + instruction(product, count: notes.count)
    }

    /// The first message for Memory › Optimize: read every item, then merge, reword, and remove in one file, changing nothing else.
    public static func optimizePrompt(_ product: Product) -> String {
        let notes = sorted(product.memory ?? [])
        return """
        Optimize \(product.name)'s \(Brand.name) memory. It has \(notes.count) of \(maxItems) items; every one is in your prompt and in the Memory section of the context file, each with an id in brackets.

        Goal: the shortest list that keeps every lasting fact a future session needs.
        1. Merge items that repeat or overlap into one clear sentence. Keep the kind: a rule if any merged item is a rule.
        2. Reword vague or long items so each is one specific sentence.
        3. Remove items that are task progress, out of date, or that the code, README, or CLAUDE.md already say plainly. Check the code before you call something out of date.
        4. Keep the person's rules (items not added by an agent) unless one is an exact repeat. Never add a secret value.

        Write every change in one `\(relativePath)` in this folder, for example:
        {"remove": ["a1b2c3d4", "e5f6a7b8"], "add": [{"kind": "rule", "text": "The merged sentence."}], "edit": [{"id": "c9d0e1f2", "text": "Clearer wording."}]}
        Do not change any other file. When it is written, list what you merged, reworded, and removed, with a reason for each, and stop. \(Brand.name) applies it within seconds; the person can restore anything removed from the Memory tab.
        """
    }

    // MARK: Changes

    /// Wording or kind for one item, found by its short id.
    public struct Edit: Codable, Hashable, Sendable {
        public var id: String
        public var text: String?
        public var kind: String?
        public init(id: String, text: String? = nil, kind: String? = nil) { self.id = id; self.text = text; self.kind = kind }
    }

    /// What an agent or the command line asks for. Applied in this order: remove, edit, add,
    /// so a merge (remove the overlapping items, add the one that replaces them) frees its own room.
    public struct Change: Codable, Hashable, Sendable {
        public var add: [Entry]
        public var edit: [Edit]
        /// Short ids (or full UUIDs) of the items to remove.
        public var remove: [String]

        public init(add: [Entry] = [], edit: [Edit] = [], remove: [String] = []) {
            self.add = add
            self.edit = edit
            self.remove = remove
        }

        enum CodingKeys: String, CodingKey { case add, edit, remove }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            add = try c.decodeIfPresent([Entry].self, forKey: .add) ?? []
            edit = try c.decodeIfPresent([Edit].self, forKey: .edit) ?? []
            remove = try c.decodeIfPresent([String].self, forKey: .remove) ?? []
        }

        public var isEmpty: Bool { add.isEmpty && edit.isEmpty && remove.isEmpty }

        /// At most `maxFileEntries` of each, so one file cannot flood the list.
        func capped() -> Change {
            Change(add: Array(add.prefix(maxFileEntries)), edit: Array(edit.prefix(maxFileEntries)), remove: Array(remove.prefix(maxItems)))
        }

        public static func + (lhs: Change, rhs: Change) -> Change {
            Change(add: lhs.add + rhs.add, edit: lhs.edit + rhs.edit, remove: lhs.remove + rhs.remove)
        }
    }

    /// What applying a change did.
    public struct Outcome: Sendable {
        public var notes: [MemoryNote]
        public var added: [MemoryNote] = []
        public var edited: [MemoryNote] = []
        public var removed: [MemoryNote] = []
        /// Left out because the list is full.
        public var leftOut = 0
        /// Ids that match no item, or more than one.
        public var unknownIDs: [String] = []

        public var changed: Bool { !added.isEmpty || !edited.isEmpty || !removed.isEmpty }

        /// "removed 3, added 1", for messages.
        public var summary: String {
            [(removed.count, "removed"), (edited.count, "edited"), (added.count, "added")]
                .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
        }
    }

    /// The item an id means: a short id of at least 4 characters, or a full UUID. nil when none or several match.
    public static func find(_ id: String, in notes: [MemoryNote]) -> MemoryNote? {
        let wanted = id.trimmingCharacters(in: CharacterSet(charactersIn: " []#")).lowercased()
        guard wanted.count >= 4 else { return nil }
        let matches = notes.filter { $0.id.uuidString.lowercased().hasPrefix(wanted) }
        return matches.count == 1 ? matches[0] : nil
    }

    static func kind(_ text: String?) -> MemoryNote.Kind? {
        MemoryNote.Kind(rawValue: (text ?? "").lowercased().trimmingCharacters(in: .whitespaces))
    }

    /// Removes, edits, then adds. Repeats and empty entries are skipped; an edit to text another item already has is skipped.
    public static func apply(_ change: Change, to notes: [MemoryNote], by agent: String?, now: Date = .now) -> Outcome {
        var outcome = Outcome(notes: notes)
        for id in change.remove {
            guard let note = find(id, in: outcome.notes) else { outcome.unknownIDs.append(id); continue }
            outcome.notes.removeAll { $0.id == note.id }
            outcome.removed.append(note)
        }
        for edit in change.edit {
            guard let note = find(edit.id, in: outcome.notes), let index = outcome.notes.firstIndex(where: { $0.id == note.id }) else {
                outcome.unknownIDs.append(edit.id)
                continue
            }
            var updated = note
            if let text = edit.text {
                let clean = self.clean(text)
                let others = outcome.notes.filter { $0.id != note.id }
                if !clean.isEmpty, !contains(clean, in: others) { updated.text = clean }
            }
            if let kind = kind(edit.kind) { updated.kind = kind }
            guard updated != note else { continue }
            outcome.notes[index] = updated
            outcome.edited.removeAll { $0.id == updated.id }
            outcome.edited.append(updated)
        }
        for entry in change.add {
            guard let note = make(entry.text, kind: kind(entry.kind) ?? .note, addedBy: agent, now: now), !contains(note.text, in: outcome.notes) else { continue }
            guard outcome.notes.count < maxItems else { outcome.leftOut += 1; continue }
            outcome.notes.append(note)
            outcome.added.append(note)
        }
        return outcome
    }

    /// The memory with the agent's entries added, the ones added, and how many were left out because the list is full.
    public static func merge(_ entries: [Entry], into notes: [MemoryNote], by agent: String?, now: Date = .now)
        -> (notes: [MemoryNote], added: [MemoryNote], leftOut: Int) {
        let outcome = apply(Change(add: entries), to: notes, by: agent, now: now)
        return (outcome.notes, outcome.added, outcome.leftOut)
    }

    // MARK: The agent's file

    public struct Entry: Codable, Hashable, Sendable {
        public var text: String
        public var kind: String?
        public init(text: String, kind: String? = nil) { self.text = text; self.kind = kind }
    }

    /// One checkout's file: what it holds and the exact bytes read, so the app empties it only if nothing was added since.
    public struct Inbox: Hashable, Sendable {
        public var folder: String
        public var change: Change
        public var data: Data
        public var entries: [Entry] { change.add }
    }

    public static func parse(_ data: Data) -> Change? {
        (try? JSONDecoder().decode(Change.self, from: data))?.capped()
    }

    public static func read(_ product: Product) -> [Inbox] {
        product.checkouts.compactMap { read(folder: $0.path) }
    }

    public static func read(folder: String) -> Inbox? {
        let url = URL(fileURLWithPath: folder).appending(path: relativePath)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maxFileBytes,
              let data = try? Data(contentsOf: url), let change = parse(data) else { return nil }
        return Inbox(folder: folder, change: change, data: data)
    }

    /// Empties the file once its changes are applied. Left alone if the agent wrote to it after it was read.
    public static func empty(_ inbox: Inbox) {
        let url = URL(fileURLWithPath: inbox.folder).appending(path: relativePath)
        guard (try? Data(contentsOf: url)) == inbox.data else { return }
        try? Data("{\"add\": []}\n".utf8).write(to: url, options: .atomic)
    }
}

// MARK: Command line queue

// `forgedeck memory <product> add|edit|remove|merge|apply` cannot write portfolio.json, so each change is queued as its own
// file in <data folder>/inbox/memory, like `issue add`, and the app applies it within seconds or when it next starts.

public enum MemoryInbox {
    public struct Entry: Codable, Hashable, Sendable {
        public var id = UUID()
        public var productID: UUID
        public var productSlug: String
        public var change: ProductMemory.Change
        public var createdAt: Date
        /// "cli" today.
        public var source: String

        public init(productID: UUID, productSlug: String, change: ProductMemory.Change, createdAt: Date = .now, source: String = "cli") {
            self.productID = productID
            self.productSlug = productSlug
            self.change = change
            self.createdAt = createdAt
            self.source = source
        }
    }

    public struct Pending: Hashable, Sendable {
        public var url: URL
        public var entry: Entry
    }

    public static func directory(_ location: StoreLocation) -> URL {
        location.directory.appending(path: "inbox/memory", directoryHint: .isDirectory)
    }

    @discardableResult
    public static func add(_ change: ProductMemory.Change, to product: Product, location: StoreLocation, now: Date = .now) throws -> Entry {
        let folder = directory(location)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let entry = Entry(productID: product.id, productSlug: product.slug, change: change, createdAt: now)
        let data = try JSONCoding.encoder(pretty: false).encode(entry)
        let name = "\(now.timeIntervalSince1970)-\(entry.id.uuidString)"
        let temporary = folder.appending(path: ".\(name).tmp")
        try data.write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try FileManager.default.moveItem(at: temporary, to: folder.appending(path: "\(name).json"))
        return entry
    }

    /// Changes waiting for the app, oldest first. Files that cannot be read are returned in `unreadable`.
    public static func pending(_ location: StoreLocation) -> (items: [Pending], unreadable: [URL]) {
        let folder = directory(location)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        var items: [Pending] = [], unreadable: [URL] = []
        let decoder = JSONCoding.decoder()
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = folder.appending(path: name)
            if let data = try? Data(contentsOf: url), let entry = try? decoder.decode(Entry.self, from: data) {
                items.append(Pending(url: url, entry: entry))
            } else {
                unreadable.append(url)
            }
        }
        return (items.sorted { $0.entry.createdAt < $1.entry.createdAt }, unreadable)
    }

    public static func stamp(_ location: StoreLocation) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: directory(location).path))?[.modificationDate] as? Date
    }

    /// The product a queued change is for: by id, then by slug. nil when it is gone or a demo.
    public static func productIndex(_ entry: Entry, in portfolio: Portfolio) -> Int? {
        guard let index = portfolio.products.firstIndex(where: { $0.id == entry.productID })
                ?? portfolio.products.firstIndex(where: { $0.slug == entry.productSlug && !entry.productSlug.isEmpty }),
              !portfolio.products[index].isDemo else { return nil }
        return index
    }

    public static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }
}
