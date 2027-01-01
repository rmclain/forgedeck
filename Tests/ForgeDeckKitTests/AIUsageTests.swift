import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct AIUsageTests {
    let now = ISO8601DateFormatter().date(from: "2026-11-15T15:30:00Z")!
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func claudeLine(_ time: String, id: String, request: String, input: Int, output: Int, cacheRead: Int = 0, text: String = "hello") -> String {
        #"{"parentUuid":"x","message":{"id":"\#(id)","model":"claude-opus-5-5","role":"assistant","content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output),"server_tool_use":{"web_search_requests":0}}},"requestId":"\#(request)","type":"assistant","timestamp":"\#(time)"}"#
    }

    @Test func claudeCodeTokensAreCountedOnceAndNoTextIsKept() throws {
        let root = try makeTempDir("claude projects")
        defer { removeTemp(root) }
        let project = root.appending(path: "-Users-me-code")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines = [
            claudeLine("2026-11-15T13:10:00.000Z", id: "msg_1", request: "req_1", input: 100, output: 50, cacheRead: 1_000, text: "SECRET-CONVERSATION-MARKER"),
            claudeLine("2026-11-15T13:10:00.000Z", id: "msg_1", request: "req_1", input: 100, output: 50, cacheRead: 1_000),
            claudeLine("2026-11-15T14:00:00.000Z", id: "msg_2", request: "req_2", input: 200, output: 100),
            claudeLine("2026-11-14T09:00:00.000Z", id: "msg_3", request: "req_3", input: 5_000, output: 1_000),
            #"{"type":"user","message":{"role":"user","content":"\"usage\":{\"input_tokens\":999999}"},"timestamp":"2026-11-15T13:00:00.000Z"}"#,
        ]
        try write(lines.joined(separator: "\n") + "\n", to: project.appending(path: "session.jsonl"))
        let usage = try #require(AIUsageReader.claudeCode(projects: root, profile: root.appending(path: "none.json"), now: now, calendar: utc))
        #expect(usage.today == TokenCounts(input: 300, output: 150, cacheWrite: 0, cacheRead: 1_000))
        #expect(usage.windows.isEmpty)
        #expect(usage.block?.fresh == 450)
        #expect(usage.blockStart == ISO8601DateFormatter().date(from: "2026-11-15T13:00:00Z"))
        #expect(usage.blockEnd == ISO8601DateFormatter().date(from: "2026-11-15T18:00:00Z"))
        #expect(usage.largestBlock == 6_000)
        #expect(usage.daily.suffix(2) == [6_000, 450])
        #expect(usage.daily.count == 7 && usage.daily.first == 0)
        #expect(usage.byModel.map(\.model) == ["claude-opus-5-5"])
        #expect(!String(describing: usage).contains("SECRET-CONVERSATION-MARKER"))
    }

    @Test func noRecentClaudeActivityMeansAFreshWindow() throws {
        let root = try makeTempDir("claude projects")
        defer { removeTemp(root) }
        let project = root.appending(path: "p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try write(claudeLine("2026-11-15T05:00:00.000Z", id: "m", request: "r", input: 10, output: 10), to: project.appending(path: "s.jsonl"))
        let usage = try #require(AIUsageReader.claudeCode(projects: root, profile: root.appending(path: "none.json"), now: now, calendar: utc))
        #expect(usage.block == nil)
        #expect(usage.today.fresh == 20)
    }

    @Test func claudeLimitsComeFromWhatClaudeCodeSavedAndNothingPersonalIsKept() throws {
        let root = try makeTempDir("claude profile")
        defer { removeTemp(root) }
        let project = root.appending(path: "projects/p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try write(claudeLine("2026-11-15T14:00:00.000Z", id: "m", request: "r", input: 10, output: 10), to: project.appending(path: "s.jsonl"))
        let profile = root.appending(path: ".claude.json")
        let saved = #"""
        {"oauthAccount":{"accountUuid":"acct-1","emailAddress":"PERSONAL-EMAIL-MARKER","organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_5x"},
         "cachedUsageUtilization":{"accountUuid":"acct-1","fetchedAtMs":1763215200000,"utilization":{
           "five_hour":{"utilization":100,"resets_at":"2026-11-15T17:39:59.592917+00:00"},
           "seven_day":{"utilization":69,"resets_at":"2026-11-19T08:59:59.592937+00:00"},
           "limits":[{"kind":"session","percent":100,"resets_at":"2026-11-15T17:39:59.592917+00:00","scope":null},
                     {"kind":"weekly_all","percent":69,"resets_at":"2026-11-19T08:59:59.592937+00:00","scope":null},
                     {"kind":"weekly_scoped","percent":52,"resets_at":"2026-11-19T08:59:59.593109+00:00","scope":{"model":{"id":null,"display_name":"Fable"}}}]}}}
        """#
        try write(saved, to: profile)
        let usage = try #require(AIUsageReader.claudeCode(projects: root.appending(path: "projects"), profile: profile, now: now, calendar: utc))
        #expect(usage.plan == "Max 5x")
        #expect(usage.source == .reportedByTool)
        #expect(usage.windows.map(\.name) == ["5-hour window", "Weekly window", "Weekly · Fable"])
        #expect(usage.windows.map(\.usedPercent) == [100, 69, 52])
        #expect(usage.windows.first?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-15T17:39:59Z")!.addingTimeInterval(0.592))
        #expect(usage.windows.first?.observedAt == Date(timeIntervalSince1970: 1_763_215_200))
        #expect(usage.windows.first?.remainingPercent(now: now) == 0)
        #expect(!String(describing: usage).contains("PERSONAL-EMAIL-MARKER") && !String(describing: usage).contains("acct-1"))

        // Saved for another account than the one signed in now: no limits, only the plan.
        try write(saved.replacingOccurrences(of: #""accountUuid":"acct-1","fetchedAtMs""#, with: #""accountUuid":"acct-2","fetchedAtMs""#), to: profile)
        let other = try #require(AIUsageReader.claudeLimits(profile: profile))
        #expect(other.plan == "Max 5x" && other.windows.isEmpty)

        // An older Claude Code without the named list still gives both windows.
        let old = try #require(JSONSerialization.jsonObject(with: Data(#"{"five_hour":{"utilization":12.5,"resets_at":"2026-11-15T17:00:00+00:00"},"seven_day":{"utilization":30,"resets_at":null}}"#.utf8)) as? [String: Any])
        let windows = AIUsageReader.claudeWindows(old, observed: now)
        #expect(windows.map(\.name) == ["5-hour window"] && windows.first?.usedPercent == 12.5)
        #expect(AIUsageReader.claudePlan(type: "claude_pro", tier: nil) == "Pro")
    }

    @Test func claudeCodeIsAskedForItsLimitsWithNothingElseRunning() async throws {
        let request = ClaudeLimitCheck.request(claude: URL(fileURLWithPath: "/usr/local/bin/claude"),
                                               base: ["PATH": "/usr/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "HTTPS_PROXY": "http://proxy"])
        #expect(request.arguments.contains("--no-session-persistence") && request.arguments.contains("--strict-mcp-config"))
        #expect(request.arguments[request.arguments.firstIndex(of: "--tools")! + 1] == "")
        #expect(request.arguments[request.arguments.firstIndex(of: "--setting-sources")! + 1] == "")
        #expect(request.environment?["CLAUDECODE"] == nil && request.environment?["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(request.environment?["DISABLE_AUTOUPDATER"] == "1" && request.environment?["HTTPS_PROXY"] == "http://proxy")
        let input = String(decoding: try #require(request.stdin), as: UTF8.self)
        #expect(input.contains(#""subtype":"get_usage""#) && !input.contains("\"type\":\"user\""))

        let answer = [
            #"{"type":"control_response","response":{"subtype":"success","request_id":"initialize","response":{"commands":[]}}}"#,
            #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits_available":true,"subscription_type":"max","rate_limits":{"five_hour":{"utilization":11,"resets_at":"2026-11-15T17:50:00.314990+00:00"},"seven_day":{"utilization":2,"resets_at":"2026-11-22T09:00:00.315011+00:00"}}}}}"#,
        ].joined(separator: "\n")
        let windows = try #require(ClaudeLimitCheck.parse(answer, observed: now))
        #expect(windows.map(\.name) == ["5-hour window", "Weekly window"] && windows.map(\.usedPercent) == [11, 2])
        #expect(ClaudeLimitCheck.parse(#"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits_available":false}}}"#, observed: now) == nil)
        #expect(ClaudeLimitCheck.parse(#"{"type":"control_response","response":{"subtype":"error","request_id":"usage","error":"Unsupported control request subtype"}}"#, observed: now) == nil)

        // A fresh check wins over an older saved copy; an older check loses to a newer one.
        let root = try makeTempDir("claude check")
        defer { removeTemp(root) }
        let project = root.appending(path: "projects/p")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try write(claudeLine("2026-11-15T14:00:00.000Z", id: "m", request: "r", input: 10, output: 10), to: project.appending(path: "s.jsonl"))
        let profile = root.appending(path: ".claude.json")
        try write(#"{"cachedUsageUtilization":{"fetchedAtMs":1763200000000,"utilization":{"five_hour":{"utilization":90,"resets_at":"2026-11-15T17:00:00+00:00"}}}}"#, to: profile)
        let usage = try #require(AIUsageReader.claudeCode(projects: root.appending(path: "projects"), profile: profile, checked: windows, now: now, calendar: utc))
        #expect(usage.windows.first?.usedPercent == 11)
        var older = windows
        older[0].observedAt = Date(timeIntervalSince1970: 1_763_100_000)
        let stale = try #require(AIUsageReader.claudeCode(projects: root.appending(path: "projects"), profile: profile, checked: [older[0]], now: now, calendar: utc))
        #expect(stale.windows.first?.usedPercent == 90)
    }

    func codexLine(_ time: String, used5h: Double, resets5h: Date, usedWeek: Double, resetsWeek: Date, input: Int) -> String {
        #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(input / 2),"cache_write_input_tokens":0,"output_tokens":10,"reasoning_output_tokens":5,"total_tokens":\#(input + 10)}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used5h),"window_minutes":300,"resets_at":\#(Int(resets5h.timeIntervalSince1970))},"secondary":{"used_percent":\#(usedWeek),"window_minutes":10080,"resets_at":\#(Int(resetsWeek.timeIntervalSince1970))},"plan_type":"plus"}}}"#
    }

    @Test func codexLimitsAreTheNewestReportAndAPassedResetShowsAsReset() throws {
        let root = try makeTempDir("codex sessions")
        defer { removeTemp(root) }
        let folder = root.appending(path: "2026/11/15")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = [
            #"{"timestamp":"2026-11-15T14:00:00.000Z","type":"turn_context","payload":{"model":"gpt-6"}}"#,
            codexLine("2026-11-15T14:00:00.000Z", used5h: 40, resets5h: now.addingTimeInterval(3_600), usedWeek: 20, resetsWeek: now.addingTimeInterval(86_400), input: 1_000),
            codexLine("2026-11-15T15:00:00.000Z", used5h: 61, resets5h: now.addingTimeInterval(1_800), usedWeek: 22, resetsWeek: now.addingTimeInterval(-60), input: 2_000),
        ]
        try write(lines.joined(separator: "\n") + "\n", to: folder.appending(path: "rollout.jsonl"))
        let usage = try #require(AIUsageReader.codex(sessions: root, now: now, calendar: utc))
        #expect(usage.source == .reportedByTool)
        #expect(usage.plan == "Plus")
        let fiveHour = try #require(usage.windows.first { $0.windowMinutes == 300 })
        #expect(fiveHour.usedPercent == 61)
        #expect(fiveHour.remainingPercent(now: now) == 39)
        let weekly = try #require(usage.windows.first { $0.windowMinutes == 10_080 })
        #expect(weekly.hasReset(now: now))
        #expect(weekly.remainingPercent(now: now) == nil)
        #expect(usage.today.cacheRead == 1_500)
        #expect(usage.today.output == 20, "output already includes reasoning")
        #expect(usage.byModel.first?.model == "gpt-6")
    }

    /// The answer `codex app-server` 0.179 gave on 2027-01-01, with a second limit added and the account changed.
    static let codexAnswer = #"""
    {"id":"initialize","result":{"userAgent":"forgedeck/0.179.0"}}
    {"method":"skills/changed","params":{}}
    {"id":"limits","result":{"rateLimits":{"limitId":"codex","limitName":null,"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1798835449},"secondary":{"usedPercent":4,"windowDurationMins":10080,"resetsAt":1799373405},"planType":"plus"},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1798835449}},"spark":{"limitId":"spark","limitName":"Spark","primary":{"usedPercent":50,"windowDurationMins":10080,"resetsAt":1799373405},"secondary":null}},"accountId":"ACCOUNT-MARKER"}}
    """#

    @Test func codexIsAskedForItsLimitsWithoutStartingAThread() throws {
        let request = CodexLimitCheck.request(codex: URL(fileURLWithPath: "/bin/codex"))
        #expect(request.arguments == ["app-server"] && request.holdStdinUntil == #""id":"limits""#)
        #expect(!String(decoding: CodexLimitCheck.input, as: UTF8.self).contains("thread"))
        let answer = try #require(CodexLimitCheck.parse(Self.codexAnswer, observed: now))
        #expect(answer.plan == "Plus")
        #expect(answer.windows.map(\.name) == ["5-hour window", "Weekly window", "Spark · Weekly"])
        #expect(answer.windows.map(\.usedPercent) == [12, 4, 50])
        #expect(answer.windows[1].resetsAt == Date(timeIntervalSince1970: 1_799_373_405))
        #expect(!String(describing: answer).contains("ACCOUNT-MARKER"))
        #expect(CodexLimitCheck.parse(#"{"id":"limits","error":{"code":-32600,"message":"not signed in"}}"#, observed: now) == nil)
    }

    @Test func aCodexCheckReplacesOldLogsButNotNewerOnes() throws {
        let root = try makeTempDir("codex checked")
        defer { removeTemp(root) }
        let line = codexLine("2026-11-15T15:00:00.000Z", used5h: 61, resets5h: now.addingTimeInterval(1_800), usedWeek: 22, resetsWeek: now.addingTimeInterval(9_000), input: 2_000)
        // A later limit for one model is not the plan's limit.
        let other = codexLine("2026-11-15T15:10:00.000Z", used5h: 99, resets5h: now, usedWeek: 99, resetsWeek: now, input: 2).replacingOccurrences(of: #""limit_id":"codex""#, with: #""limit_id":"spark""#)
        try write(line + "\n" + other + "\n", to: root.appending(path: "rollout.jsonl"))
        let logged = ISO8601DateFormatter().date(from: "2026-11-15T15:00:00Z")!
        var answer = try #require(CodexLimitCheck.parse(Self.codexAnswer, observed: logged.addingTimeInterval(60)))
        let fresh = try #require(AIUsageReader.codex(sessions: root, checked: answer, now: now, calendar: utc))
        #expect(fresh.windows.first?.usedPercent == 12 && fresh.today.total > 0)
        answer.observedAt = logged.addingTimeInterval(-60)
        #expect(AIUsageReader.codex(sessions: root, checked: answer, now: now, calendar: utc)?.windows.first?.usedPercent == 61)
        // Codex just installed: no logs yet, and its limits still show.
        let empty = try #require(AIUsageReader.codex(sessions: root.appending(path: "none"), checked: answer, now: now, calendar: utc))
        #expect(empty.windows.count == 3 && empty.source == .reportedByTool && empty.daily.count == 7)
    }

    @Test func grokReportsItsPlanLimit() throws {
        let text = #"{"status":"ok","plan":"Pro","period":"weekly","usedPercent":42.5,"resetsAt":"2026-11-20T00:00:00Z","payAsYouGo":{"mode":"limited","usedCents":250,"limitCents":1000},"partialFailure":null}"#
        let answer = try #require(GrokLimitCheck.parse(text, observed: now))
        let tool = GrokLimitCheck.tool(answer)
        #expect(tool.plan == "Pro" && tool.windows.map(\.name) == ["Weekly window"] && tool.windows.first?.usedPercent == 42.5)
        #expect(tool.note.contains("$2.50 of $10.00") && !tool.countsTokens)
        #expect(AgentHeadroom.left("grok", usage: [tool], now: now) == 57.5)
        let monthly = GrokLimitCheck.parse(text.replacingOccurrences(of: "weekly", with: "monthly"), observed: now)
        #expect(monthly?.windows.first?.name == "Monthly window" && monthly?.windows.first?.windowMinutes == 43_200)
    }

    @Test func grokWithoutAPlanLimitSaysWhy() {
        for (status, words) in [("modelEndpoint", "own model endpoint"), ("apiKey", "API key"), ("managedByTeam", "your team"), ("noBillingData", "No usage")] {
            let answer = GrokLimitCheck.parse(#"{"status":"\#(status)"}"#, observed: now)
            #expect(answer?.status?.contains(words) == true && answer?.windows.isEmpty == true)
            #expect(answer.map { AgentHeadroom.left("grok", usage: [GrokLimitCheck.tool($0)], now: now) } == .some(nil))
        }
        #expect(GrokLimitCheck.parse(#"{"status":"ok","plan":null,"period":null,"usedPercent":null,"resetsAt":null}"#, observed: now)?.status == "Limit not known")
        #expect(GrokLimitCheck.parse("Not signed in", observed: now) == nil)
    }

    @Test func theShortLineIsTheTightestLimitThatStillApplies() {
        func window(_ name: String, _ used: Double, _ reset: TimeInterval) -> UsageWindow {
            UsageWindow(name: name, usedPercent: used, windowMinutes: 300, resetsAt: now.addingTimeInterval(reset), observedAt: now)
        }
        var tool = ToolUsage(tool: "Codex", source: .reportedByTool, windows: [window("old", 99, -60), window("a", 20, 600), window("b", 70, 600)], note: "")
        #expect(tool.summary(now: now).window?.name == "b" && tool.summary(now: now).left == 30)
        tool.windows = [window("old", 99, -60)]
        #expect(tool.summary(now: now).left == 100)
        tool.windows = []
        #expect(tool.summary(now: now).left == nil && tool.summary(now: now).text == "Not used today")
        tool.today = TokenCounts(input: 1_000, output: 500)
        #expect(tool.summary(now: now).text == "1.5k tokens today")
        tool.status = "Uses an API key"
        #expect(tool.summary(now: now).text == "Uses an API key")
    }

    @Test func aRemovedToolWithOnlyOldLogsIsNotShown() {
        var tool = ToolUsage(tool: "OpenCode", source: .countedFromLogs, daily: [0, 0, 0, 0, 0, 0, 0], note: "")
        #expect(!AIUsageReader.isCurrent(tool) { _ in false })
        #expect(AIUsageReader.isCurrent(tool) { $0 == "opencode" })
        tool.daily[3] = 12
        #expect(AIUsageReader.isCurrent(tool) { _ in false })
    }

    @Test func openCodeIsReadFromItsDatabaseWithoutTouchingText() throws {
        let root = try makeTempDir("opencode")
        defer { removeTemp(root) }
        let db = root.appending(path: "opencode.db").path
        let stamp = Int64(now.addingTimeInterval(-600).timeIntervalSince1970 * 1000)
        let old = Int64(now.addingTimeInterval(-30 * 86_400).timeIntervalSince1970 * 1000)
        let sql = """
        CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
        CREATE TABLE part (id TEXT, data TEXT);
        INSERT INTO part VALUES ('p', '{"text":"SECRET-OPENCODE-MARKER"}');
        INSERT INTO message VALUES ('a','s',\(stamp),\(stamp),'{"role":"assistant","modelID":"claude-opus-5-5","cost":0.17,"tokens":{"input":2,"output":97,"reasoning":3,"cache":{"write":388,"read":832072}}}');
        INSERT INTO message VALUES ('b','s',\(stamp),\(stamp),'{"role":"user"}');
        INSERT INTO message VALUES ('c','s',\(old),\(old),'{"role":"assistant","modelID":"x","cost":9.0,"tokens":{"input":1,"output":1,"reasoning":0,"cache":{"write":0,"read":0}}}');
        """
        _ = try runTool("/usr/bin/sqlite3", [db, sql])
        let usage = try #require(AIUsageReader.openCode(database: URL(fileURLWithPath: db), now: now, calendar: utc))
        #expect(usage.today == TokenCounts(input: 2, output: 100, cacheWrite: 388, cacheRead: 832_072))
        #expect(abs((usage.costToday ?? 0) - 0.17) < 0.0001)
        #expect(abs((usage.cost7d ?? 0) - 0.17) < 0.0001)
        #expect(!String(describing: usage).contains("SECRET-OPENCODE-MARKER"))
        #expect(AIUsageReader.openCode(database: root.appending(path: "missing.db"), now: now) == nil)
    }

    @Test func blocksStartOnTheHourAndLastFiveHours() {
        let base = ISO8601DateFormatter().date(from: "2026-11-15T08:20:00Z")!
        let blocks = AIUsageReader.blocks([(base, TokenCounts(input: 1, output: 0)),
                                           (base.addingTimeInterval(4 * 3_600), TokenCounts(input: 2, output: 0)),
                                           (base.addingTimeInterval(5 * 3_600), TokenCounts(input: 4, output: 0))])
        #expect(blocks.count == 2)
        #expect(blocks[0].start == ISO8601DateFormatter().date(from: "2026-11-15T08:00:00Z"))
        #expect(blocks[0].tokens.input == 3)
        #expect(blocks[1].tokens.input == 4)
    }

    @Test func tokenCountsReadShort() {
        #expect(TokenFormat.short(950) == "950")
        #expect(TokenFormat.short(1_500) == "1.5k")
        #expect(TokenFormat.short(52_000) == "52k")
        #expect(TokenFormat.short(2_400_000) == "2.4M")
    }
}
