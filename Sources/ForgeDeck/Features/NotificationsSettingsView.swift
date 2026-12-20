import ForgeDeckKit
import SwiftUI

/// Settings › Notifications: stateful Apprise API routing for finished plans, overnight queue completion,
/// and agents waiting on you. Config key and optional Authorization secret live only in the Keychain.
struct NotificationsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var baseURL = ""
    @State private var configKeyDraft = ""
    @State private var authSecretDraft = ""
    @State private var defaultTags = ""

    private var settings: AppriseSettings { model.appriseSettings }

    private var urlProblem: String? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if case .failure(let violation) = AppriseNotifications.normalizedBaseURL(trimmed) {
            return violation.description
        }
        return nil
    }

    private var examplePlanTag: String {
        var previewProduct = Product(name: "My App")
        previewProduct.slug = "my-app"
        return AppriseNotifications.resolvedTags(settings: previewSettings, event: .planFinished, product: previewProduct)
            ?? "All untagged URLs in config key"
    }

    private var previewSettings: AppriseSettings {
        var copy = settings
        copy.defaultTags = defaultTags
        return copy
    }

    var body: some View {
        Section {
            Toggle("Send push notifications through Apprise", isOn: binding(\.enabled))
            LabeledContent("Apprise API URL") {
                TextField("", text: $baseURL, prompt: Text("https://apprise.tailnet.ts.net"))
                    .labelsHidden()
                    .onSubmit { commitBaseURL() }
            }
            if let urlProblem {
                Text(urlProblem)
                    .font(.caption)
                    .foregroundStyle(Ink.err)
            }
            LabeledContent("Config key") {
                VStack(alignment: .trailing, spacing: Space.xs) {
                    HStack(spacing: Space.sm) {
                        SecureField("", text: $configKeyDraft, prompt: Text(model.hasAppriseConfigKey ? "Stored in Keychain (enter to replace)" : "Stateful /notify/{key}"))
                            .labelsHidden()
                            .onSubmit { saveConfigKey() }
                        Button("Save") { saveConfigKey() }
                            .disabled(configKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if model.hasAppriseConfigKey {
                            Button("Clear") { model.clearAppriseConfigKey() }
                        }
                    }
                    Text(model.hasAppriseConfigKey ? "Stored in the macOS Keychain." : "Required for stateful POST /notify/{key}.")
                        .font(.caption)
                        .foregroundStyle(model.hasAppriseConfigKey ? Ink.ok : Ink.text3)
                }
            }
            Picker("Authentication", selection: binding(\.authScheme)) {
                ForEach(AppriseSettings.AuthScheme.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if settings.authScheme != .none {
                LabeledContent(settings.authScheme == .bearer ? "Bearer token" : "Credentials") {
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        HStack(spacing: Space.sm) {
                            SecureField("", text: $authSecretDraft,
                                        prompt: Text(model.hasAppriseAuthSecret
                                                     ? "Stored in Keychain (enter to replace)"
                                                     : (settings.authScheme == .bearer ? "Token" : "username:password")))
                                .labelsHidden()
                                .onSubmit { saveAuthSecret() }
                            Button("Save") { saveAuthSecret() }
                                .disabled(authSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if model.hasAppriseAuthSecret {
                                Button("Clear") { model.clearAppriseAuthSecret() }
                            }
                        }
                        Text(model.hasAppriseAuthSecret ? "Stored in the macOS Keychain." : "Sent only in the Authorization header.")
                            .font(.caption)
                            .foregroundStyle(model.hasAppriseAuthSecret ? Ink.ok : Ink.text3)
                    }
                }
            }
            LabeledContent("Connection") {
                HStack(spacing: Space.sm) {
                    if let test = model.appriseTestResult {
                        Text(test.summary)
                            .font(.caption)
                            .foregroundStyle(test.ok ? Ink.ok : Ink.err)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    } else if let last = model.appriseLastEvent {
                        Text("\(last.summary) · \(RelativeTime.short(last.at, now: model.now))")
                            .font(.caption)
                            .foregroundStyle(last.ok ? Ink.text2 : Ink.err)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    Button(model.appriseTestBusy ? "Sending…" : "Send Test") {
                        commitBaseURL()
                        commitDefaultTags()
                        Task { await model.sendTestAppriseNotification() }
                    }
                    .disabled(model.appriseTestBusy || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || urlProblem != nil || !model.hasAppriseConfigKey)
                }
            }
        } header: { Text("Apprise API (Stateful)") } footer: {
            Text("Pushes JSON to POST /notify/{key} on your Apprise API server so Apprise can route notifications to Pushover, Discord, Slack, ntfy, Telegram, email, and more. Use your Tailnet HTTPS URL (for example https://apprise.your-tailnet.ts.net) or http://localhost. The config key and auth secret stay in the macOS Keychain and are never exported.")
        }

        Section {
            Toggle("Plan finished", isOn: binding(\.notifyPlanFinished))
            Toggle("Also notify when you manually click Mark Done", isOn: binding(\.notifyOnManualDone))
                .disabled(!settings.notifyPlanFinished)
            Toggle("Overnight queue finished", isOn: binding(\.notifyQueueFinished))
            Toggle("Agent blocked or waiting on you", isOn: binding(\.notifyAgentWaiting))
        } header: { Text("Events") } footer: {
            Text("Plan finished fires once all chosen tasks pass verification and automatic review gates. Agent waiting fires only when the overseer and autonomous helpers cannot unblock a task on their own.")
        }

        Section {
            LabeledContent("Default tags") {
                TextField("", text: $defaultTags, prompt: Text("forgedeck"))
                    .labelsHidden()
                    .onSubmit { commitDefaultTags() }
            }
            Toggle("Include event tag (plan-finished, queue-finished, agent-waiting)", isOn: binding(\.includeEventTag))
            Toggle("Include product slug and per-product tags", isOn: binding(\.includeProductTag))
            Picker("Message format", selection: binding(\.format)) {
                ForEach(AppriseSettings.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            LabeledContent("Example tag") {
                Text(examplePlanTag)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Ink.text2)
                    .textSelection(.enabled)
            }
        } header: { Text("Routing Tags") } footer: {
            Text("Apprise matches comma-separated tags with OR and space-separated tags with AND. Set per-product routing tags or mute notifications on a product's Settings tab.")
        }
        .onAppear {
            baseURL = settings.baseURL
            defaultTags = settings.defaultTags
        }
        .onDisappear {
            commitBaseURL()
            commitDefaultTags()
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<AppriseSettings, Value>) -> Binding<Value> {
        Binding(get: { model.appriseSettings[keyPath: path] }, set: { model.appriseSettings[keyPath: path] = $0 })
    }

    private func commitBaseURL() {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != model.appriseSettings.baseURL else { return }
        model.appriseSettings.baseURL = trimmed
    }

    private func commitDefaultTags() {
        let trimmed = defaultTags.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != model.appriseSettings.defaultTags else { return }
        model.appriseSettings.defaultTags = trimmed
    }

    private func saveConfigKey() {
        if model.saveAppriseConfigKey(configKeyDraft) {
            configKeyDraft = ""
        }
    }

    private func saveAuthSecret() {
        if model.saveAppriseAuthSecret(authSecretDraft) {
            authSecretDraft = ""
        }
    }
}
