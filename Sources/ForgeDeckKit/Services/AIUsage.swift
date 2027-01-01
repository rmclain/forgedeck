import Foundation
import SQLite3

// AI tool usage from the files those tools keep on this Mac. Only numbers are read: token
// counts, rate-limit percentages, and costs. Message text is never read or kept, and nothing
// is sent anywhere. Not real time: it reflects the tools' own logs, refreshed every few minutes.

public struct TokenCounts: Sendable, Equatable, Codable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0
    public init() {}
    public init(input: Int, output: Int, cacheWrite: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    public var total: Int { input + output + cacheWrite + cacheRead }
    /// Input and output, without cache reads: closer to the work done.
    public var fresh: Int { input + output + cacheWrite }

    public static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output, cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead)
    }
}

/// A plan limit as the tool reported it.
public struct UsageWindow: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date
    /// When the tool last reported this number.
    public var observedAt: Date

    /// Once the reset time has passed, the reported number is history, not the current state.
    public func hasReset(now: Date = .now) -> Bool { resetsAt <= now }
    public func remainingPercent(now: Date = .now) -> Double? { hasReset(now: now) ? nil : max(0, 100 - usedPercent) }

    /// A day or less before a window of a day or longer resets, with at least this share unused.
    public static let expiringWithin: TimeInterval = 86_400
    public static let expiringUnusedPercent = 20.0

    /// Usage that is about to go to waste: a weekly (or longer) window that resets within a day with a good share left.
    /// Short windows like the 5-hour one are left out: they reset all the time.
    public func isExpiringUnused(now: Date = .now) -> Bool {
        guard windowMinutes >= 1_440, let left = remainingPercent(now: now) else { return false }
        return left >= Self.expiringUnusedPercent && resetsAt.timeIntervalSince(now) <= Self.expiringWithin
    }
}

public struct ModelTokens: Sendable, Equatable, Identifiable {
    public var id: String { model }
    public var model: String
    public var tokens: TokenCounts
    public var cost: Double?
}

public struct ToolUsage: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable { case reportedByTool, countedFromLogs }
    public var id: String { tool }
    public var tool: String
    public var source: Source
    public var plan: String?
    public var windows: [UsageWindow] = []
    public var today = TokenCounts()
    public var costToday: Double?
    public var cost7d: Double?
    /// The current 5-hour activity block, counted from the logs. Plans reset on rolling windows like this one.
    public var block: TokenCounts?
    public var blockStart: Date?
    public var blockEnd: Date?
    /// The largest earlier block, to put the current one in proportion.
    public var largestBlock: Int?
    /// Seven days, oldest first. nil for a day with no use.
    public var daily: [Int?] = []
    public var byModel: [ModelTokens] = []
    public var lastActivity: Date?
    public var note: String
    /// False for a tool that reports limits but keeps no token counts on this Mac (agy). The panel hides the token rows.
    public var countsTokens = true
    /// A few words in place of a limit, when the tool says why it has none.
    public var status: String?

    /// The one line a collapsed card shows: the tightest limit that still applies, else what is known.
    public struct Summary: Sendable, Equatable {
        /// The window the line is about. nil when it is about something else.
        public var window: UsageWindow?
        /// Percent left. nil when the tool reports no limit.
        public var left: Double?
        public var text: String
    }

    public func summary(now: Date = .now) -> Summary {
        if let tightest = windows.filter({ !$0.hasReset(now: now) }).max(by: { $0.usedPercent < $1.usedPercent }) {
            return Summary(window: tightest, left: tightest.remainingPercent(now: now),
                           text: "\(tightest.name) · resets \(RelativeTime.short(tightest.resetsAt, now: now))")
        }
        if !windows.isEmpty { return Summary(left: 100, text: "Every limit has reset since it was last seen") }
        if let status { return Summary(text: status) }
        guard countsTokens else { return Summary(text: "No limits reported") }
        return Summary(text: today.fresh > 0 ? "\(TokenFormat.short(today.fresh)) tokens today" : "Not used today")
    }

    /// Windows whose unused share resets within a day.
    public func expiring(now: Date = .now) -> [UsageWindow] { windows.filter { $0.isExpiringUnused(now: now) } }
}

public enum AIUsageReader {
    public static let blockHours = 5.0

    static func day(_ date: Date, calendar: Calendar) -> Date { calendar.startOfDay(for: date) }

    static func dailySeries(_ perDay: [Date: Int], now: Date, calendar: Calendar) -> [Int?] {
        let today = calendar.startOfDay(for: now)
        return (0..<7).reversed().map { offset in
            let date = calendar.date(byAdding: .day, value: -offset, to: today)!
            // The logs cover the whole week, so a day without use is a real zero.
            return perDay[date] ?? 0
        }
    }

    /// Splits activity into 5-hour blocks the way rolling plan windows work: a block starts at the
    /// hour of its first message and lasts five hours; a message after that starts a new block.
    static func blocks(_ events: [(Date, TokenCounts)]) -> [(start: Date, end: Date, tokens: TokenCounts)] {
        var blocks: [(start: Date, end: Date, tokens: TokenCounts)] = []
        let calendar = Calendar(identifier: .gregorian)
        for (date, tokens) in events.sorted(by: { $0.0 < $1.0 }) {
            if let last = blocks.last, date < last.end {
                blocks[blocks.count - 1].tokens = last.tokens + tokens
            } else {
                let hour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
                blocks.append((hour, hour.addingTimeInterval(blockHours * 3_600), tokens))
            }
        }
        return blocks
    }

    // MARK: Fast field extraction

    /// Parsed events per file, reused while a file's size and date are unchanged.
    final class FileCache: @unchecked Sendable {
        struct Entry { var size: Int; var modified: Date; var events: [(key: String, date: Date, model: String, tokens: TokenCounts)] }
        private let lock = NSLock()
        private var entries: [String: Entry] = [:]
        func get(_ path: String, size: Int, modified: Date) -> Entry? {
            lock.withLock { entries[path].flatMap { $0.size == size && $0.modified == modified ? $0 : nil } }
        }
        func set(_ path: String, _ entry: Entry) { lock.withLock { entries[path] = entry } }
    }

    static let claudeCache = FileCache()

    /// Scans a Claude Code log as bytes. Lines are found with memchr and fields with memmem, so the
    /// large message text is never decoded. Returns one event per assistant response with usage.
    static func scanClaudeLog(_ data: Data) -> [(key: String, date: Date, model: String, tokens: TokenCounts)] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var out: [(key: String, date: Date, model: String, tokens: TokenCounts)] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = raw.count
            func find(_ needle: String, from: Int, to: Int) -> Int? {
                needle.utf8CString.withUnsafeBufferPointer { pattern -> Int? in
                    let length = pattern.count - 1
                    guard to - from >= length, let hit = memmem(base + from, to - from, pattern.baseAddress, length) else { return nil }
                    return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                }
            }
            func string(after key: String, from: Int, to: Int) -> String? {
                guard let at = find("\"\(key)\":\"", from: from, to: to) else { return nil }
                let begin = at + key.utf8.count + 4
                guard let quote = memchr(base + begin, 0x22, to - begin) else { return nil }
                let end = base.distance(to: quote.assumingMemoryBound(to: UInt8.self))
                return String(decoding: UnsafeBufferPointer(start: base + begin, count: end - begin), as: UTF8.self)
            }
            var start = 0
            while start < count {
                let end = memchr(base + start, 0x0A, count - start).map { base.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } ?? count
                defer { start = end + 1 }
                guard find("\"type\":\"assistant\"", from: start, to: end) != nil,
                      let usageAt = find("\"usage\":{", from: start, to: end) else { continue }
                // Match braces to cut out the usage object alone.
                var index = usageAt + 8, depth = 0, inString = false, escaped = false, close = -1
                while index < end {
                    let byte = base[index]
                    if inString {
                        if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                    } else if byte == 0x22 { inString = true }
                    else if byte == 0x7B { depth += 1 }
                    else if byte == 0x7D { depth -= 1; if depth == 0 { close = index; break } }
                    index += 1
                }
                guard close > 0,
                      let usage = try? JSONSerialization.jsonObject(with: Data(bytes: base + usageAt + 8, count: close - usageAt - 7)) as? [String: Any],
                      let stamp = string(after: "timestamp", from: start, to: end), let date = iso.date(from: stamp) ?? plain.date(from: stamp) else { continue }
                let tokens = TokenCounts(input: usage["input_tokens"] as? Int ?? 0, output: usage["output_tokens"] as? Int ?? 0,
                                         cacheWrite: usage["cache_creation_input_tokens"] as? Int ?? 0, cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0)
                guard tokens.total > 0 else { continue }
                let messageAt = find("\"message\":", from: start, to: end) ?? start
                let key = "\(string(after: "id", from: messageAt, to: end) ?? "")|\(string(after: "requestId", from: start, to: end) ?? "")"
                out.append((key, date, string(after: "model", from: messageAt, to: end) ?? "unknown", tokens))
            }
        }
        return out
    }

    // MARK: Claude Code limits

    /// The plan limits Claude Code saved the last time it checked the account (on start, and for /usage), in
    /// `~/.claude.json` under `cachedUsageUtilization`. Only percentages, reset times, and the plan tier are read;
    /// the account's name, email, and IDs stay in the file. A copy saved for another account than the one signed
    /// in now is ignored. Nothing is sent anywhere.
    public static func claudeLimits(profile: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude.json"))
        -> (plan: String?, windows: [UsageWindow])? {
        guard let size = try? profile.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 << 20,
              let data = try? Data(contentsOf: profile),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let account = json["oauthAccount"] as? [String: Any]
        let plan = claudePlan(type: account?["organizationType"] as? String,
                              tier: account?["organizationRateLimitTier"] as? String ?? account?["userRateLimitTier"] as? String)
        guard let cache = json["cachedUsageUtilization"] as? [String: Any],
              let usage = cache["utilization"] as? [String: Any],
              let fetched = number(cache["fetchedAtMs"]), fetched > 0 else { return plan.map { ($0, []) } }
        if let saved = cache["accountUuid"] as? String, let current = account?["accountUuid"] as? String, saved != current {
            return plan.map { ($0, []) }
        }
        let observed = Date(timeIntervalSince1970: fetched / 1_000)
        return (plan, claudeWindows(usage, observed: observed))
    }

    static func claudeWindows(_ usage: [String: Any], observed: Date) -> [UsageWindow] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String else { return nil }
            // Python writes six fractional digits; Foundation reads three.
            let trimmed = text.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
            return iso.date(from: trimmed) ?? ISO8601DateFormatter().date(from: text)
        }
        var windows: [UsageWindow] = []
        // The newer list names each limit, including weekly limits for one model.
        if let limits = usage["limits"] as? [[String: Any]] {
            for limit in limits {
                guard let percent = number(limit["percent"]), let resets = date(limit["resets_at"]) else { continue }
                let model = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                switch limit["kind"] as? String {
                case "session": windows.append(UsageWindow(name: "5-hour window", usedPercent: percent, windowMinutes: 300, resetsAt: resets, observedAt: observed))
                case "weekly_all": windows.append(UsageWindow(name: "Weekly window", usedPercent: percent, windowMinutes: 10_080, resetsAt: resets, observedAt: observed))
                case "weekly_scoped" where model != nil:
                    windows.append(UsageWindow(name: "Weekly · \(model!)", usedPercent: percent, windowMinutes: 10_080, resetsAt: resets, observedAt: observed))
                default: continue
                }
            }
        }
        if windows.isEmpty {
            for (key, name, minutes) in [("five_hour", "5-hour window", 300), ("seven_day", "Weekly window", 10_080),
                                         ("seven_day_opus", "Weekly · Opus", 10_080), ("seven_day_sonnet", "Weekly · Sonnet", 10_080)] {
                guard let window = usage[key] as? [String: Any], let percent = number(window["utilization"]),
                      let resets = date(window["resets_at"]) else { continue }
                windows.append(UsageWindow(name: name, usedPercent: percent, windowMinutes: minutes, resetsAt: resets, observedAt: observed))
            }
        }
        var seen = Set<String>()
        return windows.filter { seen.insert($0.name).inserted }.map { window in
            var window = window
            window.usedPercent = min(100, max(0, window.usedPercent))
            return window
        }
    }

    /// "Max 5x", "Pro", and so on, from the tier names Claude Code keeps.
    static func claudePlan(type: String?, tier: String?) -> String? {
        if let tier, let range = tier.range(of: #"max_(\d+)x"#, options: .regularExpression) {
            return "Max " + tier[range].dropFirst(4)
        }
        switch type {
        case "claude_max": return "Max"
        case "claude_pro": return "Pro"
        case "claude_team": return "Team"
        case "claude_enterprise": return "Enterprise"
        default: return nil
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    // MARK: Claude Code

    /// Counts tokens from Claude Code's session logs (~/.claude/projects/*/*.jsonl) modified in the last
    /// eight days. Each response is counted once, by message id and request id.
    public static func claudeCode(projects: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude/projects"),
                                  profile: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude.json"),
                                  checked: [UsageWindow]? = nil, now: Date = .now, calendar: Calendar = .current) -> ToolUsage? {
        guard var usage = claudeCodeLogs(projects: projects, now: now, calendar: calendar) else { return nil }
        if let limits = claudeLimits(profile: profile) {
            usage.plan = limits.plan
            // A check that just ran is newer than the copy Claude Code saved, unless the saved one is newer still.
            let saved = limits.windows.first?.observedAt ?? .distantPast
            let windows = checked.flatMap { fresh in (fresh.first?.observedAt ?? .distantPast) >= saved ? fresh : nil } ?? limits.windows
            if !windows.isEmpty {
                usage.windows = windows
                usage.source = .reportedByTool
                usage.note = "Limits are what Claude Code saved when it last checked your account (when it starts, and for /usage). "
                    + "A window whose reset time has passed starts again at zero. Tokens are counted from its logs."
            }
        }
        return usage
    }

    static func claudeCodeLogs(projects: URL, now: Date, calendar: Calendar) -> ToolUsage? {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        let cutoff = now.addingTimeInterval(-8 * 86_400)
        var files: [URL] = []
        for folder in folders {
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            files += entries.filter { url in
                url.pathExtension == "jsonl"
                    && ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { $0 > cutoff } ?? false)
            }
        }
        var seen = Set<String>()
        var events: [(Date, TokenCounts)] = []
        var models: [String: TokenCounts] = [:]
        for file in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            let modified = values?.contentModificationDate ?? .distantPast
            var parsed: [(key: String, date: Date, model: String, tokens: TokenCounts)]
            if let cached = claudeCache.get(file.path, size: size, modified: modified) {
                parsed = cached.events
            } else {
                guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
                parsed = scanClaudeLog(data)
                claudeCache.set(file.path, FileCache.Entry(size: size, modified: modified, events: parsed))
            }
            for event in parsed where event.date > cutoff {
                guard event.key == "|" || seen.insert(event.key).inserted else { continue }
                events.append((event.date, event.tokens))
                if calendar.isDate(event.date, inSameDayAs: now) {
                    models[event.model, default: TokenCounts()] = models[event.model, default: TokenCounts()] + event.tokens
                }
            }
        }
        guard !events.isEmpty else {
            return ToolUsage(tool: "Claude Code", source: .countedFromLogs, note: "No Claude Code activity in the last week.")
        }
        var perDay: [Date: Int] = [:]
        var today = TokenCounts()
        for (date, tokens) in events {
            perDay[day(date, calendar: calendar), default: 0] += tokens.fresh
            if calendar.isDate(date, inSameDayAs: now) { today = today + tokens }
        }
        let allBlocks = blocks(events)
        let current = allBlocks.last.flatMap { $0.end > now ? $0 : nil }
        let largest = allBlocks.dropLast(current == nil ? 0 : 1).map(\.tokens.fresh).max()
        return ToolUsage(tool: "Claude Code", source: .countedFromLogs, today: today, block: current?.tokens,
                         blockStart: current?.start, blockEnd: current?.end, largestBlock: largest,
                         daily: dailySeries(perDay, now: now, calendar: calendar),
                         byModel: models.map { ModelTokens(model: $0.key, tokens: $0.value, cost: nil) }.sorted { $0.tokens.total > $1.tokens.total },
                         lastActivity: events.map(\.0).max(),
                         note: "Claude Code has not saved its plan limits on this Mac yet; run /usage in Claude Code once. Tokens are counted from its logs; cache reads are cheap and shown apart.")
    }

    // MARK: Codex

    /// Reads Codex's own rate-limit report (the newest `token_count` event in ~/.codex/sessions) and
    /// counts tokens from its sessions in the last eight days.
    public static func codex(sessions: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".codex/sessions"),
                             checked: CodexLimitCheck.Answer? = nil, now: Date = .now, calendar: Calendar = .current) -> ToolUsage? {
        let logged = codexLogs(sessions: sessions, now: now, calendar: calendar)
        guard let checked else { return logged }
        // Codex may have run since the check, and then its log is the newer report.
        if let logged, let reported = logged.windows.first?.observedAt, reported > checked.observedAt { return logged }
        var usage = logged ?? ToolUsage(tool: "Codex", source: .reportedByTool, daily: dailySeries([:], now: now, calendar: calendar), note: "")
        usage.source = .reportedByTool
        usage.windows = checked.windows
        if let plan = checked.plan { usage.plan = plan }
        usage.note = "Limits are what Codex reported when \(Brand.name) last asked it. Tokens are counted from its logs."
        return usage
    }

    static func codexLogs(sessions: URL, now: Date, calendar: Calendar) -> ToolUsage? {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: sessions, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let cutoff = now.addingTimeInterval(-8 * 86_400)
        var files: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate { files.append((url, date)) }
        }
        guard !files.isEmpty else { return nil }
        files.sort { $0.1 > $1.1 }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var latestLimits: (Date, [String: Any])?
        var events: [(Date, TokenCounts)] = []
        var models: [String: TokenCounts] = [:]
        for (index, (file, modified)) in files.enumerated() where index == 0 || modified > cutoff {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            var model = "codex"
            for line in text.split(separator: "\n") {
                if line.contains("\"turn_context\""), let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   let payload = record["payload"] as? [String: Any], let name = payload["model"] as? String {
                    model = name
                }
                guard line.contains("\"token_count\""),
                      let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let payload = record["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                      let stamp = record["timestamp"] as? String, let date = iso.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) else { continue }
                // Other limit IDs are for one model or feature; the plan's own is "codex" (older versions send none).
                if let limits = payload["rate_limits"] as? [String: Any], (limits["limit_id"] as? String ?? "codex") == "codex", latestLimits.map({ date > $0.0 }) ?? true { latestLimits = (date, limits) }
                if date > cutoff, let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any] {
                    let cached = last["cached_input_tokens"] as? Int ?? 0
                    // output_tokens already includes reasoning_output_tokens: Codex's total is input plus output.
                    let tokens = TokenCounts(input: max(0, (last["input_tokens"] as? Int ?? 0) - cached),
                                             output: last["output_tokens"] as? Int ?? 0,
                                             cacheWrite: last["cache_write_input_tokens"] as? Int ?? 0, cacheRead: cached)
                    events.append((date, tokens))
                    if calendar.isDate(date, inSameDayAs: now) { models[model, default: TokenCounts()] = models[model, default: TokenCounts()] + tokens }
                }
            }
        }
        var windows: [UsageWindow] = []
        var plan: String?
        if let (observed, limits) = latestLimits {
            plan = (limits["plan_type"] as? String).map { $0.capitalized }
            for (key, fallback) in [("primary", "5-hour window"), ("secondary", "Weekly window")] {
                guard let window = limits[key] as? [String: Any], let used = window["used_percent"] as? Double,
                      let minutes = window["window_minutes"] as? Int else { continue }
                let reset = (window["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                    ?? (window["resets_in_seconds"] as? Double).map { observed.addingTimeInterval($0) } ?? observed
                let name = minutes == 300 ? "5-hour window" : minutes == 10_080 ? "Weekly window" : fallback
                windows.append(UsageWindow(name: name, usedPercent: used, windowMinutes: minutes, resetsAt: reset, observedAt: observed))
            }
        }
        var perDay: [Date: Int] = [:]
        var today = TokenCounts()
        for (date, tokens) in events {
            perDay[day(date, calendar: calendar), default: 0] += tokens.fresh
            if calendar.isDate(date, inSameDayAs: now) { today = today + tokens }
        }
        return ToolUsage(tool: "Codex", source: windows.isEmpty ? .countedFromLogs : .reportedByTool, plan: plan, windows: windows, today: today,
                         daily: dailySeries(perDay, now: now, calendar: calendar),
                         byModel: models.map { ModelTokens(model: $0.key, tokens: $0.value, cost: nil) }.sorted { $0.tokens.total > $1.tokens.total },
                         lastActivity: latestLimits?.0 ?? events.map(\.0).max(),
                         note: "Limits are what Codex reported after its last request. A window whose reset time has passed starts again at zero.")
    }

    // MARK: OpenCode

    /// Reads token counts and OpenCode's own cost figures from its database, read-only.
    public static func openCode(database: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".local/share/opencode/opencode.db"),
                                now: Date = .now, calendar: Calendar = .current) -> ToolUsage? {
        guard FileManager.default.fileExists(atPath: database.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        let since = Int64(now.addingTimeInterval(-8 * 86_400).timeIntervalSince1970 * 1000)
        // Only numeric fields leave SQLite. Message parts (the text) are not touched.
        let sql = """
        SELECT time_created, json_extract(data,'$.modelID'), json_extract(data,'$.cost'),
               json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.output'), json_extract(data,'$.tokens.reasoning'),
               json_extract(data,'$.tokens.cache.write'), json_extract(data,'$.tokens.cache.read')
        FROM message WHERE time_created >= ? AND json_extract(data,'$.role') = 'assistant'
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, since)
        var perDay: [Date: Int] = [:]
        var today = TokenCounts()
        var costToday = 0.0, cost7d = 0.0
        var models: [String: (TokenCounts, Double)] = [:]
        var last: Date?
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        while sqlite3_step(statement) == SQLITE_ROW {
            let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1000)
            let model = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? "unknown"
            let cost = sqlite3_column_double(statement, 2)
            let tokens = TokenCounts(input: Int(sqlite3_column_int64(statement, 3)),
                                     output: Int(sqlite3_column_int64(statement, 4)) + Int(sqlite3_column_int64(statement, 5)),
                                     cacheWrite: Int(sqlite3_column_int64(statement, 6)), cacheRead: Int(sqlite3_column_int64(statement, 7)))
            last = max(last ?? date, date)
            perDay[day(date, calendar: calendar), default: 0] += tokens.fresh
            if date > weekAgo { cost7d += cost }
            if calendar.isDate(date, inSameDayAs: now) {
                today = today + tokens
                costToday += cost
                let entry = models[model] ?? (TokenCounts(), 0)
                models[model] = (entry.0 + tokens, entry.1 + cost)
            }
        }
        return ToolUsage(tool: "OpenCode", source: .countedFromLogs, today: today, costToday: costToday, cost7d: cost7d,
                         daily: dailySeries(perDay, now: now, calendar: calendar),
                         byModel: models.map { ModelTokens(model: $0.key, tokens: $0.value.0, cost: $0.value.1) }.sorted { $0.tokens.total > $1.tokens.total },
                         lastActivity: last,
                         note: "Costs are OpenCode's own estimates at API prices. With a subscription login the provider may not bill them.")
    }

    /// Fixed sample numbers for screenshots and the design gallery. Never shown as real data.
    public static func sample(now: Date = .now) -> [ToolUsage] {
        let hour = Calendar(identifier: .gregorian).dateInterval(of: .hour, for: now.addingTimeInterval(-7_200))?.start ?? now
        return [
            ToolUsage(tool: "Claude Code", source: .reportedByTool, plan: "Max 5x",
                      windows: [UsageWindow(name: "5-hour window", usedPercent: 38, windowMinutes: 300, resetsAt: hour.addingTimeInterval(5 * 3_600), observedAt: now.addingTimeInterval(-300)),
                                UsageWindow(name: "Weekly window", usedPercent: 54, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(2 * 86_400), observedAt: now.addingTimeInterval(-300)),
                                UsageWindow(name: "Weekly · Fable", usedPercent: 41, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(2 * 86_400), observedAt: now.addingTimeInterval(-300))],
                      today: TokenCounts(input: 210_000, output: 380_000, cacheWrite: 1_800_000, cacheRead: 96_000_000),
                      block: TokenCounts(input: 90_000, output: 160_000, cacheWrite: 820_000, cacheRead: 41_000_000), blockStart: hour,
                      blockEnd: hour.addingTimeInterval(5 * 3_600), largestBlock: 1_900_000, daily: [1_700_000, 3_400_000, nil, 2_500_000, 1_900_000, 1_500_000, 2_400_000],
                      byModel: [ModelTokens(model: "claude-opus-5-5", tokens: TokenCounts(input: 120_000, output: 220_000, cacheWrite: 1_000_000), cost: nil),
                                ModelTokens(model: "claude-sonnet-5-5", tokens: TokenCounts(input: 90_000, output: 160_000, cacheWrite: 800_000), cost: nil)],
                      lastActivity: now.addingTimeInterval(-120),
                      note: "Limits are what Claude Code saved when it last checked your account."),
            ToolUsage(tool: "Codex", source: .reportedByTool, plan: "Plus",
                      windows: [UsageWindow(name: "5-hour window", usedPercent: 62, windowMinutes: 300, resetsAt: now.addingTimeInterval(5_400), observedAt: now.addingTimeInterval(-900)),
                                UsageWindow(name: "Weekly window", usedPercent: 25, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(18 * 3_600), observedAt: now.addingTimeInterval(-900))],
                      today: TokenCounts(input: 40_000, output: 12_000, cacheRead: 300_000), daily: [nil, 133_000, nil, nil, 80_000, nil, 52_000],
                      lastActivity: now.addingTimeInterval(-900), note: "Limits are what Codex reported after its last request."),
            AgyLimitCheck.tool([UsageWindow(name: "Gemini Models · Weekly", usedPercent: 12, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400), observedAt: now.addingTimeInterval(-300)),
                                UsageWindow(name: "Claude and GPT models · Weekly", usedPercent: 40, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400), observedAt: now.addingTimeInterval(-300))]),
            GrokLimitCheck.tool(.init(plan: "SuperGrok", windows: [UsageWindow(name: "Weekly window", usedPercent: 31, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(3 * 86_400), observedAt: now.addingTimeInterval(-300))])),
        ]
    }

    /// Every tool found on this Mac.
    /// `claudeChecked`: windows from a `ClaudeLimitCheck` that just ran, used when newer than Claude Code's saved copy.
    /// `agyChecked`: windows from an `AgyLimitCheck`. agy keeps no usage file, so it shows only after a check.
    /// `codexChecked`, `grokChecked`: answers from `CodexLimitCheck` and `GrokLimitCheck`. Grok keeps no usage file either.
    public static func all(now: Date = .now, claudeChecked: [UsageWindow]? = nil, codexChecked: CodexLimitCheck.Answer? = nil,
                           agyChecked: [UsageWindow]? = nil, grokChecked: GrokLimitCheck.Answer? = nil) -> [ToolUsage] {
        let found = [claudeCode(checked: claudeChecked, now: now), codex(checked: codexChecked, now: now), openCode(now: now),
                     agyChecked.map(AgyLimitCheck.tool), grokChecked.map(GrokLimitCheck.tool)].compactMap { $0 }
        return found.filter { isCurrent($0) { ExecutableLocator.find($0) != nil } }
    }

    /// False for a tool that was removed from this Mac and only left its old logs: no use this week and no program.
    static func isCurrent(_ tool: ToolUsage, isInstalled: (String) -> Bool) -> Bool {
        if tool.daily.contains(where: { ($0 ?? 0) > 0 }) { return true }
        return AgentHeadroom.program(forTool: tool.tool).map(isInstalled) ?? true
    }
}

public enum TokenFormat {
    public static func short(_ value: Int) -> String {
        switch value {
        case 1_000_000_000...: String(format: "%.1fB", Double(value) / 1_000_000_000)
        case 1_000_000...: String(format: "%.1fM", Double(value) / 1_000_000)
        case 10_000...: String(format: "%.0fk", Double(value) / 1_000)
        case 1_000...: String(format: "%.1fk", Double(value) / 1_000)
        default: "\(value)"
        }
    }
}

/// Asks Claude Code for the plan limits /usage shows, through its control protocol: one short `claude --print`
/// that answers `get_usage` and exits. Claude Code signs in and talks to Anthropic itself; ForgeDeck sees only the
/// answer. No prompt reaches a model, and no tool, MCP server, hook, setting file, or saved session is used.
public enum ClaudeLimitCheck {
    /// The panel checks at most this often.
    public static let interval: TimeInterval = 5 * 60

    public static let arguments = ["--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                   "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                                   "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#]

    public static let input = Data((#"{"type":"control_request","request_id":"initialize","request":{"subtype":"initialize"}}"# + "\n"
        + #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"# + "\n").utf8)

    /// The app's environment without what marks it as running inside another Claude Code, and with no self-update.
    public static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base.filter { !["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT"].contains($0.key) }
        environment["DISABLE_AUTOUPDATER"] = "1"
        return environment
    }

    public static func request(claude: URL, base: [String: String] = ProcessInfo.processInfo.environment) -> ProcessRequest {
        ProcessRequest(executable: claude, arguments: arguments, workingDirectory: FileManager.default.temporaryDirectory,
                       environment: environment(base), timeout: 25, stdin: input, maxOutputBytes: 2_000_000)
    }

    /// The windows in Claude Code's answer; nil when it did not answer, or has no limits to give (signed out, or an API key).
    public static func parse(_ stdout: String, observed: Date) -> [UsageWindow]? {
        for line in stdout.split(separator: "\n") where line.contains("\"control_response\"") {
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let response = json["response"] as? [String: Any], response["request_id"] as? String == "usage",
                  response["subtype"] as? String == "success", let result = response["response"] as? [String: Any] else { continue }
            guard result["rate_limits_available"] as? Bool == true, let limits = result["rate_limits"] as? [String: Any] else { return nil }
            let windows = AIUsageReader.claudeWindows(limits, observed: observed)
            return windows.isEmpty ? nil : windows
        }
        return nil
    }

    public static func check(runner: any ProcessRunning = SystemProcessRunner(), now: Date = .now) async -> [UsageWindow]? {
        guard let claude = ExecutableLocator.find("claude"),
              let result = try? await runner.run(request(claude: claude)), result.ok else { return nil }
        return parse(result.stdout, observed: now)
    }
}

/// Asks Antigravity (agy) for the limits its /usage shows: `agy --print /usage`, a slash command that answers
/// locally from agy's own quota check and exits. No prompt reaches a model. agy prints one tab-separated line per
/// limit: group, limit name, percent remaining, reset time (ISO 8601).
public enum AgyLimitCheck {
    public static let interval: TimeInterval = 5 * 60
    public static let toolName = "Antigravity (agy)"
    public static let arguments = ["--print", "/usage"]

    public static func request(agy: URL) -> ProcessRequest {
        ProcessRequest(executable: agy, arguments: arguments, workingDirectory: FileManager.default.temporaryDirectory, timeout: 30,
                       stdin: Data(), maxOutputBytes: 200_000)
    }

    /// The windows in agy's answer; nil when none could be read (signed out, or an older agy).
    public static func parse(_ stdout: String, observed: Date) -> [UsageWindow]? {
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var windows: [UsageWindow] = []
        for line in Toolbox.stripANSI(stdout).split(separator: "\n") {
            let parts = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 4, parts[2].hasSuffix("%"), let remaining = Double(parts[2].dropLast()),
                  let reset = iso.date(from: parts[3]) ?? fractional.date(from: parts[3]) else { continue }
            let group = parts[0], label = parts[1].lowercased()
            let (period, minutes): (String?, Int) = label.contains("five hour") || label.contains("5 hour") || label.contains("5-hour") ? ("5-hour", 300)
                : label.contains("weekly") ? ("Weekly", 10_080) : label.contains("daily") ? ("Daily", 1_440) : (nil, 10_080)
            var name = period.map { "\(group) · \($0)" } ?? "\(group) · \(parts[1])"
            if windows.contains(where: { $0.name == name }) { name = "\(group) · \(parts[1])" }
            guard !windows.contains(where: { $0.name == name }) else { continue }
            windows.append(UsageWindow(name: name, usedPercent: min(100, max(0, 100 - remaining)), windowMinutes: minutes, resetsAt: reset, observedAt: observed))
        }
        return windows.isEmpty ? nil : windows
    }

    public static func tool(_ windows: [UsageWindow]) -> ToolUsage {
        ToolUsage(tool: toolName, source: .reportedByTool, windows: windows, lastActivity: nil,
                  note: "Limits are what agy reported when \(Brand.name) last asked (agy --print /usage). agy keeps no token counts on this Mac.",
                  countsTokens: false)
    }

    public static func check(runner: any ProcessRunning = SystemProcessRunner(), now: Date = .now) async -> [UsageWindow]? {
        guard let agy = ExecutableLocator.find("agy"), let result = try? await runner.run(request(agy: agy)), result.ok else { return nil }
        return parse(result.stdout, observed: now)
    }
}

/// Asks Codex for the plan limits its /status shows, through `codex app-server`, the protocol its editor extensions use:
/// initialize, then `account/rateLimits/read`, then quit. Codex signs in and asks OpenAI itself. No thread is started,
/// so no prompt reaches a model and no tool or MCP server runs. The answer also names the account; that is not kept.
public enum CodexLimitCheck {
    public static let interval: TimeInterval = 5 * 60

    public struct Answer: Sendable, Equatable {
        public var plan: String?
        public var windows: [UsageWindow]
        public var observedAt: Date
    }

    public static let input = Data(([
        #"{"id":"initialize","method":"initialize","params":{"clientInfo":{"name":"forgedeck","title":"ForgeDeck","version":"1"}}}"#,
        #"{"method":"initialized"}"#,
        #"{"id":"limits","method":"account/rateLimits/read"}"#,
    ].joined(separator: "\n") + "\n").utf8)

    /// Codex quits when its input ends, before it has an answer, so the input stays open until the answer arrives.
    public static func request(codex: URL) -> ProcessRequest {
        ProcessRequest(executable: codex, arguments: ["app-server"], workingDirectory: FileManager.default.temporaryDirectory, timeout: 25,
                       stdin: input, holdStdinUntil: #""id":"limits""#, maxOutputBytes: 2_000_000)
    }

    /// nil when Codex did not answer, or has no limits to give (signed out, or an API key).
    public static func parse(_ stdout: String, observed: Date) -> Answer? {
        for line in stdout.split(separator: "\n") where line.contains(#""id":"limits""#) {
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let result = json["result"] as? [String: Any], let main = result["rateLimits"] as? [String: Any] else { continue }
            var windows = Self.windows(main, prefix: nil, observed: observed)
            // Limits for one model come beside the plan's own, each under its ID.
            let others = (result["rateLimitsByLimitId"] as? [String: Any] ?? [:]).filter { $0.key != (main["limitId"] as? String ?? "codex") }
            for (id, value) in others.sorted(by: { $0.key < $1.key }) {
                guard let limits = value as? [String: Any] else { continue }
                windows += Self.windows(limits, prefix: limits["limitName"] as? String ?? id, observed: observed)
            }
            guard !windows.isEmpty else { return nil }
            return Answer(plan: (main["planType"] as? String).map { $0.capitalized }, windows: windows, observedAt: observed)
        }
        return nil
    }

    private static func windows(_ limits: [String: Any], prefix: String?, observed: Date) -> [UsageWindow] {
        ["primary", "secondary"].compactMap { key in
            guard let window = limits[key] as? [String: Any], let used = (window["usedPercent"] as? NSNumber)?.doubleValue,
                  let minutes = window["windowDurationMins"] as? Int, let reset = (window["resetsAt"] as? NSNumber)?.doubleValue else { return nil }
            let period = minutes == 300 ? "5-hour" : minutes == 10_080 ? "Weekly" : minutes % 1_440 == 0 ? "\(minutes / 1_440)-day" : "\(max(1, minutes / 60))-hour"
            return UsageWindow(name: prefix.map { "\($0) · \(period)" } ?? "\(period) window", usedPercent: min(100, max(0, used)),
                               windowMinutes: minutes, resetsAt: Date(timeIntervalSince1970: reset), observedAt: observed)
        }
    }

    public static func check(runner: any ProcessRunning = SystemProcessRunner(), now: Date = .now) async -> Answer? {
        guard let codex = ExecutableLocator.find("codex"), let result = try? await runner.run(request(codex: codex)) else { return nil }
        return parse(result.stdout, observed: now)
    }
}

/// Asks the Grok CLI for its plan's limit: `grok usage --json`, which answers from the account and exits. No prompt
/// reaches a model. Grok keeps no token counts this app can add up, so only the limit is shown.
public enum GrokLimitCheck {
    public static let interval: TimeInterval = 5 * 60
    public static let toolName = "Grok CLI"
    public static let arguments = ["usage", "--json"]

    public struct Answer: Sendable, Equatable {
        public var plan: String?
        public var windows: [UsageWindow] = []
        /// Why there is no limit to show, in a few words, and what it means.
        public var status: String?
        public var detail: String?
    }

    public static func request(grok: URL) -> ProcessRequest {
        ProcessRequest(executable: grok, arguments: arguments, workingDirectory: FileManager.default.temporaryDirectory, timeout: 30,
                       stdin: Data(), maxOutputBytes: 200_000)
    }

    /// nil when Grok gave no answer (signed out, or a version without `usage --json`).
    public static func parse(_ stdout: String, observed: Date) -> Answer? {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(stdout.utf8))) as? [String: Any], let status = json["status"] as? String else { return nil }
        switch status {
        case "ok": break
        case "modelEndpoint":
            return Answer(status: "Uses your own model endpoint", detail: "Grok is set to your own model endpoint, so no Grok plan limit applies. The endpoint's provider counts and bills the use.")
        case "apiKey":
            return Answer(status: "Uses an API key", detail: "Grok is signed in with an API key, which is billed by use and has no plan limit.")
        case "managedByTeam", "selfMetered":
            return Answer(status: "Limits are managed by your team", detail: "Grok leaves this account's limits to your team, so it reports none here.")
        default:
            return Answer(status: "No usage to report", detail: "Grok has no usage to report for this account.")
        }
        let iso = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var answer = Answer(plan: json["plan"] as? String, detail: payAsYouGo(json["payAsYouGo"] as? [String: Any]))
        let (name, minutes) = json["period"] as? String == "monthly" ? ("Monthly window", 43_200) : ("Weekly window", 10_080)
        guard let used = (json["usedPercent"] as? NSNumber)?.doubleValue else {
            answer.status = "Limit not known"
            return answer
        }
        if let text = json["resetsAt"] as? String, let reset = iso.date(from: text) ?? fractional.date(from: text) {
            answer.windows = [UsageWindow(name: name, usedPercent: min(100, max(0, used)), windowMinutes: minutes, resetsAt: reset, observedAt: observed)]
        } else {
            answer.status = "\(Int(used))% used, reset time not known"
        }
        return answer
    }

    /// What was spent past the plan, when the account allows it.
    private static func payAsYouGo(_ value: [String: Any]?) -> String? {
        guard let cents = (value?["usedCents"] as? NSNumber)?.doubleValue else { return nil }
        let used = String(format: "$%.2f", cents / 100)
        guard let limit = (value?["limitCents"] as? NSNumber)?.doubleValue else { return "Pay as you go: \(used) used." }
        return "Pay as you go: \(used) of \(String(format: "$%.2f", limit / 100)) used."
    }

    public static func tool(_ answer: Answer) -> ToolUsage {
        let source = "Limits are what Grok reported when \(Brand.name) last asked (grok usage --json). Token counts are not read for Grok."
        return ToolUsage(tool: toolName, source: .reportedByTool, plan: answer.plan, windows: answer.windows,
                         note: [answer.detail, source].compactMap { $0 }.joined(separator: " "), countsTokens: false, status: answer.status)
    }

    public static func check(runner: any ProcessRunning = SystemProcessRunner(), now: Date = .now) async -> Answer? {
        guard let grok = ExecutableLocator.find("grok"), let result = try? await runner.run(request(grok: grok)), result.ok else { return nil }
        return parse(result.stdout, observed: now)
    }
}
