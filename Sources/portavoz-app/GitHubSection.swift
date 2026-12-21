import IntegrationsKit
import SwiftUI
import PortavozFeatureKit

/// Settings section: the GitHub personal token used for reviewed publishing.
/// Self-contained (its Keychain state lives here, not in SettingsView);
/// the secret goes to the Keychain — never the database (D8).
struct GitHubSection: View {
    @Environment(AppServices.self) private var services
    @State private var token = ""
    @State private var hasStoredToken = false
    @State private var tokenMessage: String?

    var body: some View {
        Section("GitHub") {
            SecureField("Personal token", text: $token)
                .accessibilityIdentifier("settings-github-token")
            HStack {
                Button("Save in Keychain") {
                    let value = token
                    Task {
                        do {
                            try await services.secrets.set(value, for: .gitHubToken)
                            token = ""
                            hasStoredToken = true
                            tokenMessage = L10n.text("Token saved.")
                        } catch {
                            tokenMessage = error.localizedDescription
                        }
                    }
                }
                .disabled(token.isEmpty)
                .accessibilityIdentifier("settings-github-save")
                if hasStoredToken {
                    Button("Delete token", role: .destructive) {
                        Task {
                            if let failure = await StoredSecretDeletion.delete(
                                .gitHubToken, from: services.secrets) {
                                tokenMessage = failure
                                return
                            }
                            hasStoredToken = false
                            tokenMessage = L10n.text("Token deleted.")
                        }
                    }
                    .accessibilityIdentifier("settings-github-delete")
                }
            }
            Text(tokenExplanation)
            .font(.caption)
            .foregroundStyle(.ink3)
            if let tokenMessage {
                Text(tokenMessage).font(.caption).foregroundStyle(.ink3)
            }
        }
        .onAppear {
            guard !ProcessInfo.processInfo.arguments.contains("-use-temp-store") else {
                hasStoredToken = false
                return
            }
            Task {
                hasStoredToken =
                    (try? await services.secrets.contains(.gitHubToken)) ?? false
            }
        }
    }

    private var tokenExplanation: String {
        if hasStoredToken {
            return L10n.text(
                "A token is stored in this device’s Keychain. It is used only after you confirm a Gist or issue.")
        }
        return L10n.text(
            // swiftlint:disable:next line_length
            "For Gists, grant gist access. For issues, use a fine-grained token with Issues write access only to the repositories you choose. The token stays in Keychain.")
    }
}
