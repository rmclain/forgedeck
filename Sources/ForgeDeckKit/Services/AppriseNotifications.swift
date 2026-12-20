import Foundation

// Apprise API (stateful) push notifications.
// ForgeDeck sends POST {baseURL}/notify/{configKey} with JSON payload and routing tags so the user's
// Apprise API server routes notifications to any configured channel (Pushover, Discord, Slack, ntfy,
// Telegram, email, etc.). The config key and optional Authorization secret live only in the Keychain.

public struct AppriseSettings: Codable, Hashable, Sendable {
    public enum AuthScheme: String, CaseIterable, Codable, Sendable {
        case none, bearer, basic

        public var title: String {
            switch self {
            case .none: "None"
            case .bearer: "Bearer token"
            case .basic: "HTTP Basic (user:password)"
            }
        }
    }

    public enum Format: String, CaseIterable, Codable, Sendable {
        case markdown, text

        public var title: String {
            switch self {
            case .markdown: "Markdown"
            case .text: "Plain text"
            }
        }
    }

    /// Keychain locators. Secret values never appear in portfolio.json, audit.jsonl, or exports.
    public static let configKeyLocator = "apprise-config-key"
    public static let authSecretLocator = "apprise-auth-secret"

    public var enabled = false
    /// Base URL of the Apprise API server (e.g. https://apprise.tailnet.ts.net or http://localhost:8000).
    public var baseURL = ""
    public var authScheme: AuthScheme = .none
    public var format: Format = .markdown
    /// Optional default Apprise tag expression (comma = OR, space = AND), e.g. "forgedeck".
    public var defaultTags = ""
    /// Append event tags (plan-finished, queue-finished, agent-waiting) for Apprise tag routing.
    public var includeEventTag = true
    /// Append the product slug (and any per-product Apprise tags) for product-based routing.
    public var includeProductTag = true
    /// Event toggles.
    public var notifyPlanFinished = true
    public var notifyOnManualDone = false
    public var notifyQueueFinished = true
    public var notifyAgentWaiting = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, baseURL, authScheme, format, defaultTags, includeEventTag, includeProductTag,
             notifyPlanFinished, notifyOnManualDone, notifyQueueFinished, notifyAgentWaiting
    }

    /// Every key is optional so settings written by an older or newer build still load cleanly.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppriseSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        authScheme = try c.decodeIfPresent(AuthScheme.self, forKey: .authScheme) ?? d.authScheme
        format = try c.decodeIfPresent(Format.self, forKey: .format) ?? d.format
        defaultTags = try c.decodeIfPresent(String.self, forKey: .defaultTags) ?? d.defaultTags
        includeEventTag = try c.decodeIfPresent(Bool.self, forKey: .includeEventTag) ?? d.includeEventTag
        includeProductTag = try c.decodeIfPresent(Bool.self, forKey: .includeProductTag) ?? d.includeProductTag
        notifyPlanFinished = try c.decodeIfPresent(Bool.self, forKey: .notifyPlanFinished) ?? d.notifyPlanFinished
        notifyOnManualDone = try c.decodeIfPresent(Bool.self, forKey: .notifyOnManualDone) ?? d.notifyOnManualDone
        notifyQueueFinished = try c.decodeIfPresent(Bool.self, forKey: .notifyQueueFinished) ?? d.notifyQueueFinished
        notifyAgentWaiting = try c.decodeIfPresent(Bool.self, forKey: .notifyAgentWaiting) ?? d.notifyAgentWaiting
    }
}

extension AppSettings {
    /// Apprise notification settings, with defaults when never configured.
    public var appriseSettings: AppriseSettings {
        get { apprise ?? AppriseSettings() }
        set { apprise = newValue }
    }
}

// MARK: Events & Payloads

public enum NotificationEventKind: String, CaseIterable, Codable, Sendable {
    case planFinished = "plan-finished"
    case queueFinished = "queue-finished"
    case agentWaiting = "agent-waiting"
    case test = "test"

    public var appriseType: String {
        switch self {
        case .planFinished, .queueFinished: "success"
        case .agentWaiting: "warning"
        case .test: "info"
        }
    }

    public var title: String {
        switch self {
        case .planFinished: "Plan finished"
        case .queueFinished: "Overnight queue finished"
        case .agentWaiting: "Agent waiting"
        case .test: "Test"
        }
    }
}

public struct ApprisePayload: Codable, Hashable, Sendable {
    public var title: String
    public var body: String
    /// Apprise notification type: info, success, warning, failure.
    public var type: String
    /// Apprise input format: markdown or text.
    public var format: String
    /// Apprise tag expression (comma = OR, space = AND). Omitted when nil or empty.
    public var tag: String?

    public init(title: String, body: String, type: String = "info", format: String = "markdown", tag: String? = nil) {
        self.title = title
        self.body = body
        self.type = type
        self.format = format
        let trimmed = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tag = trimmed?.isEmpty == false ? trimmed : nil
    }
}

public enum AppriseSendResult: Hashable, Sendable {
    case sent(status: Int, tag: String?)
    case skipped(String)
    case failed(String)

    public var ok: Bool {
        if case .sent = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case .sent(let status, let tag):
            let suffix = tag.map { " (tag: \($0))" } ?? ""
            return "Sent (HTTP \(status))\(suffix)."
        case .skipped(let why): return why
        case .failed(let why): return why
        }
    }
}

// MARK: Tag routing & payload builders

public enum AppriseNotifications {
    public static let maxBodyCharacters = 1_600
    public static let maxTitleCharacters = 160

    /// Validates the Apprise API base URL using ForgeDeck's URLPolicy (HTTPS everywhere; HTTP on loopback only).
    /// Also strips trailing slashes and a trailing `/notify` segment if the user pasted the endpoint directly.
    public static func normalizedBaseURL(_ raw: String) -> Result<URL, URLPolicy.Violation> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let validated = try URLPolicy.validate(trimmed)
            guard var components = URLComponents(url: validated, resolvingAgainstBaseURL: false) else {
                return .failure(.invalid)
            }
            var path = components.path
            while path.hasSuffix("/") { path.removeLast() }
            if path.lowercased().hasSuffix("/notify") {
                path = String(path.dropLast("/notify".count))
                while path.hasSuffix("/") { path.removeLast() }
            }
            components.path = path
            components.query = nil
            components.fragment = nil
            guard let clean = components.url else { return .failure(.invalid) }
            return .success(clean)
        } catch let violation as URLPolicy.Violation {
            return .failure(violation)
        } catch {
            return .failure(.invalid)
        }
    }

    /// Validates a stateful Apprise config key (used as the path segment of `/notify/{key}`).
    public static func validateConfigKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/?#%\\"))
        guard key.rangeOfCharacter(from: forbidden) == nil else { return nil }
        return key
    }

    public enum EndpointError: Error, CustomStringConvertible, Equatable, Sendable {
        case url(URLPolicy.Violation)
        case invalidConfigKey

        public var description: String {
            switch self {
            case .url(let violation): violation.description
            case .invalidConfigKey: "The Apprise config key is empty or contains invalid characters (spaces, /, ?, #, %)."
            }
        }
    }

    /// Builds the stateful endpoint URL: `{baseURL}/notify/{configKey}`.
    public static func endpointURL(baseURL: String, configKey: String) -> Result<URL, EndpointError> {
        let base: URL
        switch normalizedBaseURL(baseURL) {
        case .success(let url): base = url
        case .failure(let violation): return .failure(.url(violation))
        }
        guard let cleanKey = validateConfigKey(configKey) else {
            return .failure(.invalidConfigKey)
        }
        return .success(base.appendingPathComponent("notify").appendingPathComponent(cleanKey))
    }

    /// Composes the Apprise `tag` field (comma-separated OR list; spaces inside a user-typed token stay as AND).
    /// Preserves order and removes case-insensitive duplicates.
    public static func resolvedTags(settings: AppriseSettings, event: NotificationEventKind, product: Product? = nil) -> String? {
        var clauses: [String] = []
        var seen = Set<String>()

        func appendRaw(_ raw: String?) {
            guard let raw else { return }
            for piece in raw.split(separator: ",") {
                let normalized = piece.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                guard !normalized.isEmpty else { continue }
                if seen.insert(normalized.lowercased()).inserted { clauses.append(normalized) }
            }
        }

        func appendAuto(_ raw: String?) {
            guard let raw else { return }
            let clean = Slug.make(raw)
            guard !clean.isEmpty else { return }
            if seen.insert(clean.lowercased()).inserted { clauses.append(clean) }
        }

        appendRaw(settings.defaultTags)
        if let product {
            appendRaw(product.appriseTags)
            if settings.includeProductTag {
                appendAuto(product.slug.isEmpty ? product.name : product.slug)
            }
        }
        if settings.includeEventTag {
            appendRaw(event.rawValue)
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: ",")
    }

    /// Builds the notification payload for a finished FeaturePlan.
    public static func planFinishedPayload(plan: FeaturePlan, product: Product, defaultAgent: String, settings: AppriseSettings,
                                           now: Date = .now) -> ApprisePayload {
        let redactor = Redactor()
        let planName = clip(redactor.redact(plan.name), max: 90)
        let productName = clip(redactor.redact(product.name), max: 50)
        let title = clip("Plan finished: \(planName) (\(productName))", max: maxTitleCharacters)

        let progress = plan.progress
        let agents = PlanHistory.agents(plan, default: defaultAgent)
        let duration = plan.executedAt.map { formatDuration(from: $0, to: plan.doneAt ?? now) }

        var meta: [String] = ["\(progress.done) of \(progress.total) step\(progress.total == 1 ? "" : "s")"]
        if !agents.isEmpty { meta.append("Agents: \(agents.joined(separator: ", "))") }
        if let duration { meta.append("Duration: \(duration)") }
        if !plan.linkedIssueIDs.isEmpty {
            let n = plan.linkedIssueIDs.count
            meta.append("\(n) linked issue\(n == 1 ? "" : "s") closed")
        }

        var lines: [String] = []
        if settings.format == .markdown {
            lines.append("**\(productName)** · \(redactor.redact(product.group))")
            lines.append(meta.joined(separator: " · "))
        } else {
            lines.append("\(productName) (\(redactor.redact(product.group)))")
            lines.append(meta.joined(separator: " · "))
        }

        let completedSteps = plan.chosenSteps.filter(\.isDone)
        if !completedSteps.isEmpty {
            lines.append("")
            for step in completedSteps.prefix(8) {
                let stepTitle = clip(redactor.redact(step.shownTitle), max: 90)
                let summary = step.summary.map { clip(redactor.redact($0), max: 110) }
                if let summary, !summary.isEmpty {
                    lines.append("- \(step.id). \(stepTitle) — \(summary)")
                } else {
                    lines.append("- \(step.id). \(stepTitle)")
                }
            }
            if completedSteps.count > 8 {
                lines.append("- …and \(completedSteps.count - 8) more step\(completedSteps.count - 8 == 1 ? "" : "s")")
            }
        }

        let body = clip(lines.joined(separator: "\n"), max: maxBodyCharacters)
        let tag = resolvedTags(settings: settings, event: .planFinished, product: product)
        return ApprisePayload(title: title, body: body, type: NotificationEventKind.planFinished.appriseType,
                              format: settings.format.rawValue, tag: tag)
    }

    /// Builds the notification payload when the overnight queue finishes all queued plans.
    public static func queueFinishedPayload(completed: [(productName: String, planName: String)], settings: AppriseSettings) -> ApprisePayload {
        let redactor = Redactor()
        let count = completed.count
        let title = count == 1 ? "Overnight queue finished (1 plan)"
            : count > 1 ? "Overnight queue finished (\(count) plans)"
            : "Overnight queue finished"

        var lines: [String] = []
        if completed.isEmpty {
            lines.append("All queued plans are complete.")
        } else {
            lines.append("Completed \(count) queued plan\(count == 1 ? "" : "s"):")
            for item in completed.prefix(12) {
                let p = clip(redactor.redact(item.productName), max: 40)
                let name = clip(redactor.redact(item.planName), max: 80)
                lines.append(settings.format == .markdown ? "- **\(p)**: \(name)" : "- \(p): \(name)")
            }
            if completed.count > 12 { lines.append("- …and \(completed.count - 12) more") }
        }

        let body = clip(lines.joined(separator: "\n"), max: maxBodyCharacters)
        let tag = resolvedTags(settings: settings, event: .queueFinished, product: nil)
        return ApprisePayload(title: title, body: body, type: NotificationEventKind.queueFinished.appriseType,
                              format: settings.format.rawValue, tag: tag)
    }

    /// Builds the notification payload when an agent is blocked or waiting on the person.
    public static func agentWaitingPayload(product: Product?, plan: FeaturePlan?, step: FeaturePlan.Step?, program: String,
                                           headline: String, reason: String, settings: AppriseSettings) -> ApprisePayload {
        let redactor = Redactor()
        let agent = AgentCatalog.name(program)
        let productName = product.map { clip(redactor.redact($0.name), max: 50) }
        let titleParts = [headline, productName].compactMap { $0 }.filter { !$0.isEmpty }
        let title = clip(titleParts.joined(separator: " · "), max: maxTitleCharacters)

        var lines: [String] = []
        if let productName {
            let group = product.map { redactor.redact($0.group) } ?? ""
            lines.append(settings.format == .markdown ? "**\(productName)** · \(group)" : "\(productName) (\(group))")
        }
        if let plan {
            var planLine = "Plan: \(clip(redactor.redact(plan.name), max: 90))"
            if let step { planLine += " · Task \(step.id): \(clip(redactor.redact(step.shownTitle), max: 80))" }
            lines.append(planLine)
        }
        lines.append("Agent: \(agent)")
        let cleanReason = clip(redactor.redact(reason.trimmingCharacters(in: .whitespacesAndNewlines)), max: 600)
        if !cleanReason.isEmpty {
            lines.append("")
            lines.append(cleanReason)
        }

        let body = clip(lines.joined(separator: "\n"), max: maxBodyCharacters)
        let tag = resolvedTags(settings: settings, event: .agentWaiting, product: product)
        return ApprisePayload(title: title, body: body, type: NotificationEventKind.agentWaiting.appriseType,
                              format: settings.format.rawValue, tag: tag)
    }

    /// Builds a test notification payload for Settings › Notifications.
    public static func testPayload(settings: AppriseSettings, hostName: String) -> ApprisePayload {
        let redactor = Redactor()
        let title = "\(Brand.name) test notification"
        let body = "Notifications from \(Brand.name) on \(redactor.redact(hostName)) are connected to Apprise API."
        let tag = resolvedTags(settings: settings, event: .test, product: nil)
        return ApprisePayload(title: title, body: body, type: NotificationEventKind.test.appriseType,
                              format: settings.format.rawValue, tag: tag)
    }

    static func formatDuration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? "\(hours)h" : "\(hours)h \(rem)m"
    }

    static func clip(_ text: String, max: Int) -> String {
        guard text.count > max, max > 1 else { return text }
        return String(text.prefix(max - 1)) + "…"
    }
}

// MARK: HTTP Client Delivery

public struct AppriseNotifier: Sendable {
    public let http: any HTTPClient
    public let keychain: any SecretStore

    public init(http: any HTTPClient = URLSessionHTTPClient(timeout: 15), keychain: any SecretStore = KeychainSecretStore()) {
        self.http = http
        self.keychain = keychain
    }

    /// Sends a payload to the configured stateful Apprise API endpoint. Never throws for network or provider errors.
    public func send(_ payload: ApprisePayload, settings: AppriseSettings, requireEnabled: Bool = true) async -> AppriseSendResult {
        if requireEnabled, !settings.enabled { return .skipped("Apprise notifications are turned off.") }
        let configKey: String
        do {
            configKey = try keychain.read(AppriseSettings.configKeyLocator)
        } catch {
            return .failed("Apprise config key is not stored in the Keychain.")
        }

        let endpoint: URL
        switch AppriseNotifications.endpointURL(baseURL: settings.baseURL, configKey: configKey) {
        case .success(let url): endpoint = url
        case .failure(let problem): return .failed(problem.description)
        }

        var authSecret: String?
        var authHeader: String?
        switch settings.authScheme {
        case .none:
            break
        case .bearer:
            guard let token = try? keychain.read(AppriseSettings.authSecretLocator), !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failed("Bearer token is not stored in the Keychain.")
            }
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            authSecret = trimmed
            authHeader = trimmed.lowercased().hasPrefix("bearer ") ? trimmed : "Bearer \(trimmed)"
        case .basic:
            guard let creds = try? keychain.read(AppriseSettings.authSecretLocator), !creds.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failed("HTTP Basic credentials are not stored in the Keychain.")
            }
            let trimmed = creds.trimmingCharacters(in: .whitespacesAndNewlines)
            authSecret = trimmed
            authHeader = "Basic \(Data(trimmed.utf8).base64EncodedString())"
        }

        let redactor = Redactor(knownValues: [configKey, authSecret].compactMap { $0 })

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("\(Brand.name)/1", forHTTPHeaderField: "User-Agent")
        if let authHeader { request.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        do {
            request.httpBody = try JSONCoding.encoder(pretty: false).encode(payload)
        } catch {
            return .failed("Could not encode Apprise payload.")
        }

        do {
            let response = try await http.send(request)
            if let (_, message, _) = HTTPFailure.problem(status: response.status, headers: response.headers) {
                let serverError = Self.extractServerError(response.body).map { redactor.redact($0) }
                if let serverError, !serverError.isEmpty {
                    return .failed("\(message) \(serverError)")
                }
                return .failed(message)
            }
            return .sent(status: response.status, tag: payload.tag)
        } catch {
            let (_, message) = HTTPFailure.problem(for: error)
            return .failed(redactor.redact(message))
        }
    }

    private static func extractServerError(_ body: Data) -> String? {
        guard !body.isEmpty, body.count <= 16_384,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = json["error"] as? String else { return nil }
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : AppriseNotifications.clip(trimmed, max: 160)
    }
}
