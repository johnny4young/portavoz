import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore
import SwiftUI

/// External intelligence credentials stay behind the application secret
/// workflow; this view owns only the user's visible preferences and feedback.
struct BYOKSettingsSection: View {
    @Binding var endpoint: String
    @Binding var model: String
    @Binding var key: String
    @Binding var isEnabled: Bool
    @Binding var hasStoredKey: Bool
    @Binding var message: String?

    let secrets: ManageSecrets
    let companionAvailable: Bool
    var showReasoningBudgetNotice = false
    var onDismissReasoningBudgetNotice: () -> Void = {}
    var onResetReasoningBudgetNotice: () -> Void = {}
    var onListModels: ((URL, String?) async throws -> [String])?

    @State private var discoveredModels: [String] = []
    @State private var isLoadingModels = false
    @State private var listModelsTask: Task<Void, Never>?

    /// A typed endpoint the HTTPS rule rejects; empty input is not an error.
    private var endpointIsRejected: Bool {
        !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && BYOKSettings.endpointURL(from: endpoint) == nil
    }

    private var validatedEndpoint: URL? {
        BYOKSettings.endpointURL(from: endpoint)
    }

    private var isReady: Bool {
        hasStoredKey
            && validatedEndpoint != nil
            && BYOKSettings.normalizedModel(model) != nil
    }

    var body: some View {
        Section("External model (BYOK)") {
            TextField(
                "Endpoint OpenAI-compatible", text: $endpoint,
                prompt: Text("https://api.openai.com/v1")
            )
            .autocorrectionDisabled()
            .accessibilityIdentifier("settings-byok-endpoint")
            if endpointIsRejected {
                Label(
                    "Use https://. Plain http:// works only on this Mac (localhost).",
                    systemImage: "lock.trianglebadge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .accessibilityIdentifier("settings-byok-endpoint-insecure")
            }
            HStack {
                TextField("Model", text: $model, prompt: Text("Model identifier"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("settings-byok-model")
                if onListModels != nil {
                    Button("List models") {
                        listModels()
                    }
                    .disabled(validatedEndpoint == nil || isLoadingModels)
                    .accessibilityIdentifier("settings-byok-list-models")
                }
            }
            if !discoveredModels.isEmpty {
                Menu("Choose model") {
                    ForEach(discoveredModels, id: \.self) { modelID in
                        Button(modelID) {
                            model = modelID
                        }
                    }
                }
                .accessibilityIdentifier("settings-byok-discovered-models")
            }
            SecureField("API key", text: $key)
                .accessibilityIdentifier("settings-byok-key")
            HStack {
                Button("Save key in Keychain") {
                    saveKey()
                }
                .disabled(key.isEmpty)
                .accessibilityIdentifier("settings-byok-save")
                if hasStoredKey {
                    Button("Delete key", role: .destructive) {
                        deleteKey()
                    }
                    .accessibilityIdentifier("settings-byok-delete")
                }
            }
            Toggle(
                "Answer Apuntador knowledge questions with this provider",
                isOn: $isEnabled
            )
            .disabled(!isReady || !companionAvailable)
            .accessibilityIdentifier("settings-byok-enabled")
            if showReasoningBudgetNotice {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label(
                        // swiftlint:disable:next line_length
                        "Your reasoning model hit the token limit before answering, so Apuntador used the on-device model. Try a faster model.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(PVDesign.caution)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-byok-reasoning-notice")
                    Spacer(minLength: 8)
                    Button("Dismiss") {
                        onDismissReasoningBudgetNotice()
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-byok-reasoning-notice-dismiss")
                }
            }
            HStack(spacing: 10) {
                Text("Sends only the detected question, never audio or meeting text.")
                    .font(.caption)
                    .foregroundStyle(.ink3)
                HowItWorksLink(
                    text: L10n.text(
                        // swiftlint:disable:next line_length
                        "Any HTTPS /chat/completions endpoint works, plus Ollama or LM Studio on this Mac. Apuntador sends only the detected question, never audio or meeting text."),
                    identifier: "settings-byok-how-it-works")
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.ink3)
            }
        }
        .onChange(of: endpoint) { _, _ in
            listModelsTask?.cancel()
            listModelsTask = nil
            isLoadingModels = false
            discoveredModels = []
            onResetReasoningBudgetNotice()
        }
        .onChange(of: model) { _, _ in
            onResetReasoningBudgetNotice()
        }
        .onDisappear {
            listModelsTask?.cancel()
            listModelsTask = nil
        }
    }

    private func listModels() {
        guard let url = validatedEndpoint, let onListModels else { return }
        let draftKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        listModelsTask?.cancel()
        isLoadingModels = true
        listModelsTask = Task { @MainActor in
            defer { isLoadingModels = false }
            do {
                let models = try await onListModels(url, draftKey.isEmpty ? nil : draftKey)
                guard !Task.isCancelled, validatedEndpoint == url else { return }
                discoveredModels = models
                if models.isEmpty {
                    message = L10n.text("No models returned by this endpoint.")
                } else if models.count == 1 {
                    message = L10n.text("Found 1 model.")
                } else {
                    message = L10n.format("Found %lld models.", Int64(models.count))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, validatedEndpoint == url else { return }
                discoveredModels = []
                message = error.localizedDescription
            }
        }
    }

    private func saveKey() {
        let value = key
        let savedHost = validatedEndpoint?.host?.lowercased()
        Task { @MainActor in
            do {
                try await secrets.set(value, for: .byokAPIKey)
                if let savedHost {
                    UserDefaults.standard.set(savedHost, forKey: BYOKSettings.apiKeyEndpointHostKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: BYOKSettings.apiKeyEndpointHostKey)
                }
                key = ""
                hasStoredKey = true
                message = L10n.text("Key saved.")
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func deleteKey() {
        Task { @MainActor in
            if let failure = await StoredSecretDeletion.delete(.byokAPIKey, from: secrets) {
                message = failure
                return
            }
            UserDefaults.standard.removeObject(forKey: BYOKSettings.apiKeyEndpointHostKey)
            hasStoredKey = false
            isEnabled = false
            message = L10n.text(
                "Key deleted. Apuntador goes back to answering only on-device.")
        }
    }
}

/// Keychain deletion for Settings credential rows. A failed delete keeps the
/// stored state so the row never claims a key is gone while it remains.
enum StoredSecretDeletion {
    /// Returns nil when the secret is gone, otherwise the message to show.
    static func delete(
        _ identifier: SecretIdentifier,
        from secrets: ManageSecrets
    ) async -> String? {
        do {
            try await secrets.delete(identifier)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
