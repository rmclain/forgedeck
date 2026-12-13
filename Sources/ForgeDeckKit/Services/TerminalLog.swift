import Foundation

// What each in-app terminal last showed, kept on disk so it can be read when the app cannot answer: a remote session
// whose IPC call failed, or a terminal that has ended. The app writes `logs/terminals/<id>.log` (plain text, ANSI
// stripped, the last `keepLines` lines) and `<id>.json` (who it belongs to and when it last printed) every few seconds
// while output changes. The CLI only reads them.
//
// The folder stays small on its own: each log is rewritten whole (never appended), at most `keepLines` lines of at most
// `maxLineLength` characters, and `prune` (at launch and every hour) removes logs of ended terminals older than
// `keepDays`, then the oldest ended ones beyond `maxFiles` or `maxBytes`, and any half-written pair.

public enum TerminalLog {
    /// Lines kept per terminal. Enough for a long agent turn, small enough to read on a phone in pieces.
    public static let keepLines = 2_000
    /// Logs of terminals that ended longer ago than this are removed when the app starts.
    public static let keepDays: Double = 3
    /// A line longer than this is cut: a minified bundle or a progress bar redrawn on one line can be megabytes.
    public static let maxLineLength = 1_000
    /// At most this many saved terminals, and this many bytes in all; the oldest ended ones go first.
    public static let maxFiles = 60
    public static let maxBytes = 40 * 1024 * 1024

    public struct Meta: Codable, Hashable, Sendable {
        public var id: UUID
        public var title: String
        public var productSlug: String?
        public var agent: String?
        public var startedAt: Date
        /// When the terminal last printed anything, as the app saw it.
        public var lastOutputAt: Date?
        /// When the app last wrote this file.
        public var updatedAt: Date
        public var isRunning: Bool
        public var state: String

        public init(id: UUID, title: String, productSlug: String?, agent: String?, startedAt: Date, lastOutputAt: Date?,
                    updatedAt: Date, isRunning: Bool, state: String) {
            self.id = id
            self.title = title
            self.productSlug = productSlug
            self.agent = agent
            self.startedAt = startedAt
            self.lastOutputAt = lastOutputAt
            self.updatedAt = updatedAt
            self.isRunning = isRunning
            self.state = state
        }

        public var shortID: String { String(id.uuidString.prefix(8)).lowercased() }
    }

    public struct Entry: Hashable, Sendable {
        public var meta: Meta
        public var lines: [String]
    }

    public static func directory(_ location: StoreLocation) -> URL {
        location.directory.appending(path: "logs", directoryHint: .isDirectory).appending(path: "terminals", directoryHint: .isDirectory)
    }

    /// The last `keepLines` lines of terminal text, without ANSI codes and trailing blank lines.
    /// Runs every few seconds for every terminal that printed, so it avoids regular expressions per line: ANSI codes
    /// are stripped only when the text has an escape at all (a terminal's buffer text usually has none), and only the
    /// last `keepLines` lines are trimmed.
    public static func clean(_ text: String) -> [String] {
        let plain = text.utf8.contains(0x1B) ? Toolbox.stripANSI(text) : text
        var raw = plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        while let last = raw.last, last.allSatisfy(\.isWhitespace) { raw.removeLast() }
        return raw.suffix(keepLines).map { line in
            let trimmed = line.reversed().drop(while: \.isWhitespace).count
            let kept = line.prefix(trimmed)
            return kept.count > maxLineLength ? String(kept.prefix(maxLineLength)) + " …" : String(kept)
        }
    }

    /// The text a log file holds for this terminal text: what `write` saves, so a caller can skip an unchanged one.
    public static func body(_ text: String) -> String { clean(text).joined(separator: "\n") + "\n" }

    /// Writes one terminal's text and facts. Never throws: a log is a convenience, not a record.
    public static func write(_ meta: Meta, text: String, location: StoreLocation) {
        write(meta, body: body(text), location: location)
    }

    /// Writes a body already made by `body(_:)`.
    public static func write(_ meta: Meta, body: String, location: StoreLocation) {
        let dir = directory(location)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data(body.utf8).write(to: dir.appending(path: "\(meta.id.uuidString).log"), options: .atomic)
        writeMeta(meta, location: location)
    }

    /// The facts of a Meta that matter to a reader, without the time it was saved: equal ones need no new write.
    public static func sameFacts(_ a: Meta, _ b: Meta) -> Bool {
        var a = a
        a.updatedAt = b.updatedAt
        return a == b
    }

    /// A Meta whose facts did not change is still written now and then, so "saved … ago" stays truthful.
    public static let metaRefresh: TimeInterval = 60

    /// Writes only the facts, for a terminal whose text has not changed.
    public static func writeMeta(_ meta: Meta, location: StoreLocation) {
        let dir = directory(location)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONCoding.encoder(pretty: true).encode(meta) {
            try? data.write(to: dir.appending(path: "\(meta.id.uuidString).json"), options: .atomic)
        }
    }

    /// Every saved terminal, newest output first.
    public static func list(_ location: StoreLocation) -> [Meta] {
        let dir = directory(location)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? JSONCoding.decoder().decode(Meta.self, from: $0) } }
            .sorted { ($0.lastOutputAt ?? $0.startedAt) > ($1.lastOutputAt ?? $1.startedAt) }
    }

    /// The saved terminal a reference names: an id prefix, or a product slug (its running terminal with the newest
    /// output, else its newest). nil when nothing matches or an id prefix is ambiguous.
    public static func find(_ ref: String, location: StoreLocation) -> Meta? {
        let all = list(location)
        let lower = ref.lowercased()
        let byID = all.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
        if byID.count == 1 { return byID[0] }
        let forProduct = all.filter { $0.productSlug?.lowercased() == lower }
        return forProduct.first(where: \.isRunning) ?? forProduct.first
    }

    public static func read(_ meta: Meta, lines: Int, location: StoreLocation) -> Entry {
        let url = directory(location).appending(path: "\(meta.id.uuidString).log")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if all.last == "" { all.removeLast() }
        return Entry(meta: meta, lines: Array(all.suffix(max(1, lines))))
    }

    /// Keeps the folder small. Never removes a terminal in `running` (the app's live sessions), whatever its age.
    /// 1. Pairs missing their other half (a crash mid-write) go.
    /// 2. Ended terminals last written more than `keepDays` ago go.
    /// 3. While more than `maxFiles` remain or they hold more than `maxBytes`, the oldest ended one goes.
    /// Returns how many terminals' logs were removed.
    @discardableResult
    public static func prune(_ location: StoreLocation, now: Date = .now, running: Set<UUID> = [],
                             maxFiles: Int = maxFiles, maxBytes: Int = maxBytes) -> Int {
        let dir = directory(location)
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var removed = 0
        func remove(_ id: String) {
            try? fm.removeItem(at: dir.appending(path: "\(id).json"))
            try? fm.removeItem(at: dir.appending(path: "\(id).log"))
            removed += 1
        }
        // 1. Half pairs, and anything that is not a log of ours.
        let names = Set(files.map(\.lastPathComponent))
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            let other = file.pathExtension == "json" ? "\(id).log" : "\(id).json"
            guard ["json", "log"].contains(file.pathExtension), UUID(uuidString: id) != nil else {
                try? fm.removeItem(at: file)
                continue
            }
            if !names.contains(other), UUID(uuidString: id).map({ !running.contains($0) }) ?? true {
                try? fm.removeItem(at: file)
            }
        }
        // 2. Old.
        var kept: [(meta: Meta, bytes: Int)] = []
        for meta in list(location) {
            if !running.contains(meta.id), now.timeIntervalSince(meta.updatedAt) > keepDays * 86_400 {
                remove(meta.id.uuidString)
                continue
            }
            let size = (try? dir.appending(path: "\(meta.id.uuidString).log").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            kept.append((meta, size))
        }
        // 3. Too many, or too large: oldest ended first.
        var count = kept.count
        var bytes = kept.reduce(0) { $0 + $1.bytes }
        for item in kept.sorted(by: { $0.meta.updatedAt < $1.meta.updatedAt }) where count > maxFiles || bytes > maxBytes {
            guard !running.contains(item.meta.id) else { continue }
            remove(item.meta.id.uuidString)
            count -= 1
            bytes -= item.bytes
        }
        return removed
    }

    /// The lines of `current` that came after `previous`, for following a terminal. A terminal redraws and scrolls,
    /// so this finds where the end of what was seen sits in the new text; when it cannot, everything new is the last
    /// screen's worth rather than a repeat of the whole buffer.
    public static func newLines(previous: [String], current: [String], fallback: Int = 20) -> [String] {
        guard !previous.isEmpty else { return current }
        if current == previous { return [] }
        // The longest tail of `previous` (up to 8 lines, ignoring blanks at the end) found in `current`.
        let seen = Array(previous.reversed().drop { $0.isEmpty }.reversed())
        guard !seen.isEmpty else { return current }
        for size in stride(from: min(8, seen.count), through: 1, by: -1) {
            let anchor = Array(seen.suffix(size))
            if size == 1, anchor[0].trimmingCharacters(in: .whitespaces).count < 4 { break }
            var index = current.count - size
            while index >= 0 {
                if Array(current[index..<(index + size)]) == anchor {
                    return Array(current[(index + size)...])
                }
                index -= 1
            }
        }
        return Array(current.suffix(fallback))
    }
}
