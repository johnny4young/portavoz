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

    /// A typed endpoint the HTTPS rule rejects; empty input is not an error.
    private var endpointIsRejected: Bool {
        !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && BYOKSettings.endpointURL(from: endpoint) == nil
    }

    private var isReady: Bool {
        hasStoredKey
            && BYOKSettings.endpointURL(from: endpoint) != nil
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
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
            TextField("Model", text: $model, prompt: Text("gpt-4o-mini"))
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings-byok-model")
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
    }

    private func saveKey() {
        let value = key
        Task {
            do {
                try await secrets.set(value, for: .byokAPIKey)
                key = ""
                hasStoredKey = true
                message = L10n.text("Key saved.")
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func deleteKey() {
        Task {
            if let failure = await StoredSecretDeletion.delete(.byokAPIKey, from: secrets) {
                message = failure
                return
            }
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
