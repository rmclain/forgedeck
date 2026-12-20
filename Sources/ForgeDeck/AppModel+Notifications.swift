import ForgeDeckKit
import Foundation

// Apprise API push notifications for plan completions, overnight queue completion, and blocked/waiting agents.
// All secrets (the stateful Apprise config key and optional Authorization secret) live exclusively in the Keychain.

extension AppModel {
    var appriseSettings: AppriseSettings {
        get { portfolio.settings.appriseSettings }
        set {
            portfolio.settings.appriseSettings = newValue
            save()
        }
    }

    var hasAppriseConfigKey: Bool {
        let _ = appriseSecretVersion
        return keychain.exists(AppriseSettings.configKeyLocator)
    }

    var hasAppriseAuthSecret: Bool {
        let _ = appriseSecretVersion
        return keychain.exists(AppriseSettings.authSecretLocator)
    }

    @discardableResult
    func saveAppriseConfigKey(_ raw: String) -> Bool {
        guard let clean = AppriseNotifications.validateConfigKey(raw) else {
            show("Enter a valid Apprise config key (no spaces, /, ?, #, or %).", isError: true)
            return false
        }
        do {
            try keychain.write(clean, locator: AppriseSettings.configKeyLocator)
            appriseSecretVersion += 1
            appriseTestResult = nil
            record("notify.apprise.key", detail: "action=save")
            show("Saved Apprise config key in the Keychain.")
            return true
        } catch {
            show("Could not save Apprise config key: \(error.localizedDescription)", isError: true)
            return false
        }
    }

    func clearAppriseConfigKey() {
        do {
            try keychain.delete(AppriseSettings.configKeyLocator)
            appriseSecretVersion += 1
            appriseTestResult = nil
            record("notify.apprise.key", detail: "action=clear")
            show("Removed Apprise config key from the Keychain.")
        } catch {
            show("Could not remove Apprise config key: \(error.localizedDescription)", isError: true)
        }
    }

    @discardableResult
    func saveAppriseAuthSecret(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            show("Enter a token or credentials first.", isError: true)
            return false
        }
        do {
            try keychain.write(trimmed, locator: AppriseSettings.authSecretLocator)
            appriseSecretVersion += 1
            appriseTestResult = nil
            record("notify.apprise.auth", detail: "action=save scheme=\(appriseSettings.authScheme.rawValue)")
            show("Saved Apprise authentication secret in the Keychain.")
            return true
        } catch {
            show("Could not save Apprise authentication secret: \(error.localizedDescription)", isError: true)
            return false
        }
    }

    func clearAppriseAuthSecret() {
        do {
            try keychain.delete(AppriseSettings.authSecretLocator)
            appriseSecretVersion += 1
            appriseTestResult = nil
            record("notify.apprise.auth", detail: "action=clear")
            show("Removed Apprise authentication secret from the Keychain.")
        } catch {
            show("Could not remove Apprise authentication secret: \(error.localizedDescription)", isError: true)
        }
    }

    func sendTestAppriseNotification() async {
        guard !appriseTestBusy else { return }
        appriseTestBusy = true
        defer { appriseTestBusy = false }

        let settings = appriseSettings
        let payload = AppriseNotifications.testPayload(settings: settings, hostName: thisMacName)
        let notifier = makeAppriseNotifier()
        let result = await notifier.send(payload, settings: settings, requireEnabled: false)
        appriseTestResult = result
        appriseLastEvent = (at: .now, summary: "Test: \(result.summary)", ok: result.ok)
        let tagDetail = payload.tag.map { " tag=\($0)" } ?? ""
        record("notify.apprise.test", detail: "event=test\(tagDetail)", outcome: result.ok ? "ok" : "failed")
        show(result.ok ? "Sent test notification to Apprise." : "Apprise test failed: \(result.summary)", isError: !result.ok)
    }

    func notifyPlanFinished(_ plan: FeaturePlan, in product: Product, manual: Bool = false) {
        let settings = appriseSettings
        guard !product.isDemo, product.muteNotifications != true,
              settings.enabled, settings.notifyPlanFinished,
              !manual || settings.notifyOnManualDone else { return }
        let stamp = Int((plan.doneAt ?? .now).timeIntervalSince1970)
        let key = "plan-finished-\(plan.id.uuidString)-\(stamp)"
        guard notifiedEvents.insert(key).inserted else { return }

        let payload = AppriseNotifications.planFinishedPayload(
            plan: plan,
            product: product,
            defaultAgent: portfolio.agentProgram(for: product),
            settings: settings
        )
        dispatchApprise(payload, event: .planFinished, product: product, detail: "plan=\(plan.id.uuidString)")
    }

    func notifyQueueFinished(completed: [(productName: String, planName: String)]) {
        let settings = appriseSettings
        guard settings.enabled, settings.notifyQueueFinished else { return }
        let payload = AppriseNotifications.queueFinishedPayload(completed: completed, settings: settings)
        dispatchApprise(payload, event: .queueFinished, product: nil, detail: "plans=\(completed.count)")
    }

    func notifyAgentWaiting(product: Product?, plan: FeaturePlan?, step: FeaturePlan.Step?, program: String,
                            headline: String, reason: String, dedupeKey: String) {
        let settings = appriseSettings
        guard product?.isDemo != true, product?.muteNotifications != true,
              settings.enabled, settings.notifyAgentWaiting else { return }
        guard notifiedEvents.insert("wait-\(dedupeKey)").inserted else { return }

        let payload = AppriseNotifications.agentWaitingPayload(
            product: product,
            plan: plan,
            step: step,
            program: program,
            headline: headline,
            reason: reason,
            settings: settings
        )
        let planDetail = plan.map { " plan=\($0.id.uuidString)" } ?? ""
        let stepDetail = step.map { " task=\($0.id)" } ?? ""
        dispatchApprise(payload, event: .agentWaiting, product: product, detail: "agent=\(program)\(planDetail)\(stepDetail)")
    }

    private func makeAppriseNotifier() -> AppriseNotifier {
        AppriseNotifier(http: appriseHTTPClient ?? URLSessionHTTPClient(timeout: 15), keychain: keychain)
    }

    private func dispatchApprise(_ payload: ApprisePayload, event: NotificationEventKind, product: Product?, detail: String) {
        // Automated runs (snapshots/self-test) never reach the network unless a mock HTTPClient is injected.
        guard !Runtime.isAutomated || appriseHTTPClient != nil else { return }
        let settings = appriseSettings
        let notifier = makeAppriseNotifier()
        Task { [weak self] in
            let result = await notifier.send(payload, settings: settings, requireEnabled: true)
            guard let self else { return }
            let tagDetail = payload.tag.map { " tag=\($0)" } ?? ""
            self.record("notify.apprise", product: product, detail: "event=\(event.rawValue) \(detail)\(tagDetail)",
                        outcome: result.ok ? "ok" : "failed")
            self.appriseLastEvent = (at: .now, summary: "\(event.title): \(result.summary)", ok: result.ok)
            if case .failed(let why) = result {
                self.overseerNote("Apprise notification failed (\(event.title.lowercased())): \(why)", product: product)
            }
        }
    }
}
