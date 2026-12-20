import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct AppriseNotificationsTests {
    @Test func endpointURLValidatesURLPolicyAndNormalizesNotifySuffix() {
        switch AppriseNotifications.endpointURL(baseURL: "https://apprise.my-tailnet.ts.net/", configKey: "forgedeck-prod") {
        case .success(let url):
            #expect(url.absoluteString == "https://apprise.my-tailnet.ts.net/notify/forgedeck-prod")
        case .failure(let why):
            Issue.record("Expected success, got: \(why)")
        }

        switch AppriseNotifications.endpointURL(baseURL: "https://ops.example.com/apprise/notify/", configKey: "team_key") {
        case .success(let url):
            #expect(url.absoluteString == "https://ops.example.com/apprise/notify/team_key")
        case .failure(let why):
            Issue.record("Expected success, got: \(why)")
        }

        switch AppriseNotifications.endpointURL(baseURL: "http://localhost:8000", configKey: "local") {
        case .success(let url):
            #expect(url.absoluteString == "http://localhost:8000/notify/local")
        case .failure(let why):
            Issue.record("Expected loopback HTTP success, got: \(why)")
        }

        // Plain HTTP on non-loopback hosts is refused by URLPolicy.
        if case .success(let url) = AppriseNotifications.endpointURL(baseURL: "http://192.168.1.50:8000", configKey: "local") {
            Issue.record("Expected non-loopback HTTP to be refused, got \(url)")
        }

        // Embedded credentials in URL are refused by URLPolicy.
        if case .success(let url) = AppriseNotifications.endpointURL(baseURL: "https://user:pass@apprise.example.com", configKey: "local") {
            Issue.record("Expected embedded credentials to be refused, got \(url)")
        }

        // Invalid config keys are refused (cannot inject path segments or query strings).
        #expect(AppriseNotifications.validateConfigKey("") == nil)
        #expect(AppriseNotifications.validateConfigKey("bad/key") == nil)
        #expect(AppriseNotifications.validateConfigKey("bad?key=1") == nil)
        #expect(AppriseNotifications.validateConfigKey("has space") == nil)
        #expect(AppriseNotifications.validateConfigKey("valid-key_123") == "valid-key_123")
    }

    @Test func tagRoutingComposesGlobalProductAndEventTags() {
        var settings = AppriseSettings()
        settings.defaultTags = "forgedeck, ops urgent"
        settings.includeProductTag = true
        settings.includeEventTag = true

        var product = Product(name: "Billing API")
        product.slug = "billing-api"
        product.appriseTags = "client-a, Forgedeck"

        let tag = AppriseNotifications.resolvedTags(settings: settings, event: .planFinished, product: product)
        #expect(tag == "forgedeck,ops urgent,client-a,billing-api,plan-finished")

        // When all tag sources are disabled and empty, omit tag so Apprise notifies untagged targets.
        var minimal = AppriseSettings()
        minimal.defaultTags = ""
        minimal.includeProductTag = false
        minimal.includeEventTag = false
        #expect(AppriseNotifications.resolvedTags(settings: minimal, event: .queueFinished, product: nil) == nil)
    }

    @Test func payloadsIncludeContextAndRedactSecrets() {
        var settings = AppriseSettings()
        settings.defaultTags = "forgedeck"

        var product = Product(name: "Acme Portal", group: "Client Work")
        product.slug = "acme-portal"

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(4_500) // 1h 15m
        var plan = FeaturePlan(request: "Add SSO login", createdAt: start)
        plan.title = "SSO login with token ghp_1234567890abcdefghij1234567890"
        plan.phase = .done
        plan.executedAt = start
        plan.doneAt = end
        var step = FeaturePlan.Step(id: "1", title: "Wire OAuth callback")
        step.doneAt = end
        step.agent = "claude"
        step.summary = "Verified callback; masked sk_live_secretvalue123456"
        plan.steps = [step]

        let payload = AppriseNotifications.planFinishedPayload(plan: plan, product: product, defaultAgent: "claude", settings: settings, now: end)
        #expect(payload.type == "success")
        #expect(payload.format == "markdown")
        #expect(payload.tag == "forgedeck,acme-portal,plan-finished")
        #expect(payload.title.contains("Plan finished:"))
        #expect(!payload.title.contains("ghp_1234567890"))
        #expect(!payload.body.contains("sk_live_secretvalue123456"))
        #expect(payload.body.contains("1 of 1 step"))
        #expect(payload.body.contains("1h 15m"))
        #expect(payload.body.contains("Claude Code"))

        let queuePayload = AppriseNotifications.queueFinishedPayload(
            completed: [(productName: "Acme Portal", planName: "SSO login")],
            settings: settings
        )
        #expect(queuePayload.type == "success")
        #expect(queuePayload.tag == "forgedeck,queue-finished")
        #expect(queuePayload.body.contains("Acme Portal"))

        let waitPayload = AppriseNotifications.agentWaitingPayload(
            product: product, plan: plan, step: step, program: "codex",
            headline: "Agent needs you", reason: "Need approval for API_KEY=supersecretvalue", settings: settings
        )
        #expect(waitPayload.type == "warning")
        #expect(waitPayload.tag == "forgedeck,acme-portal,agent-waiting")
        #expect(!waitPayload.body.contains("supersecretvalue"))
        #expect(waitPayload.body.contains("Codex"))
    }

    @Test func notifierPostsStatefulJSONWithAuthAndHandlesFailures() async throws {
        let http = MockHTTPClient()
        http.on("/notify/my-routing-key", status: 200, json: "{\"status\": \"ok\"}")

        let keychain = MemorySecretStore([
            AppriseSettings.configKeyLocator: "my-routing-key",
            AppriseSettings.authSecretLocator: "tok-secret-999",
        ])

        var settings = AppriseSettings()
        settings.enabled = true
        settings.baseURL = "https://apprise.tailnet.ts.net"
        settings.authScheme = .bearer
        settings.defaultTags = "forgedeck"

        let notifier = AppriseNotifier(http: http, keychain: keychain)
        let payload = ApprisePayload(title: "Done", body: "All steps passed", type: "success", format: "markdown", tag: "forgedeck,plan-finished")

        let result = await notifier.send(payload, settings: settings)
        #expect(result == .sent(status: 200, tag: "forgedeck,plan-finished"))

        let req = try #require(http.requests.last)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.absoluteString == "https://apprise.tailnet.ts.net/notify/my-routing-key")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok-secret-999")
        let sentBody = try JSONDecoder().decode(ApprisePayload.self, from: try #require(req.httpBody))
        #expect(sentBody == payload)

        // Disabled skips unless requireEnabled == false (test button).
        settings.enabled = false
        let skipped = await notifier.send(payload, settings: settings)
        if case .skipped = skipped {} else { Issue.record("Expected skipped when disabled, got \(skipped)") }
        let forced = await notifier.send(payload, settings: settings, requireEnabled: false)
        #expect(forced.ok)

        // HTTP Basic auth encodes credentials in Base64.
        try keychain.write("alice:hunter2", locator: AppriseSettings.authSecretLocator)
        settings.enabled = true
        settings.authScheme = .basic
        _ = await notifier.send(payload, settings: settings)
        let basicReq = try #require(http.requests.last)
        #expect(basicReq.value(forHTTPHeaderField: "Authorization") == "Basic \(Data("alice:hunter2".utf8).base64EncodedString())")

        // Server error scrubs any secret echoed back.
        let errorHTTP = MockHTTPClient()
        errorHTTP.on("/notify/my-routing-key", status: 500, json: "{\"error\": \"failed for my-routing-key\"}")
        let errResult = await AppriseNotifier(http: errorHTTP, keychain: keychain).send(payload, settings: settings)
        if case .failed(let message) = errResult {
            #expect(!message.contains("my-routing-key"))
            #expect(message.contains("500"))
        } else {
            Issue.record("Expected failure on HTTP 500, got \(errResult)")
        }

        // Offline transport error returns failure without throwing.
        let offlineHTTP = MockHTTPClient()
        offlineHTTP.on("/notify/my-routing-key", .error(.notConnectedToInternet))
        let offlineResult = await AppriseNotifier(http: offlineHTTP, keychain: keychain).send(payload, settings: settings)
        if case .failed(let message) = offlineResult {
            #expect(message.lowercased().contains("offline"))
        } else {
            Issue.record("Expected offline failure, got \(offlineResult)")
        }
    }

    @Test func settingsDecodeBackwardCompatiblyAndExportWithholdsSecrets() throws {
        // Empty JSON object decodes with defaults.
        let decoded = try JSONCoding.decoder().decode(AppriseSettings.self, from: Data("{}".utf8))
        #expect(decoded == AppriseSettings())

        var portfolio = Portfolio()
        var apprise = AppriseSettings()
        apprise.enabled = true
        apprise.baseURL = "https://apprise.tailnet.ts.net"
        apprise.authScheme = .bearer
        portfolio.settings.apprise = apprise

        let data = try PortfolioExporter.export(portfolio)
        let export = try PortfolioExporter.validate(data)
        #expect(export.credentialPlaceholders.contains("apprise:config-key"))
        #expect(export.credentialPlaceholders.contains("apprise:auth"))
        #expect(export.portfolio.settings.apprise?.baseURL == "https://apprise.tailnet.ts.net")
    }
}
