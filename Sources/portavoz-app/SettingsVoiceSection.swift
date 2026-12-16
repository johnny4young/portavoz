import SwiftUI

/// Settings-owned presentation for the user's encrypted local voice identity.
/// Storage, capture, and model work stay behind the AppServices application
/// capability; this view owns only one visible load/enroll/delete lifecycle.
struct SettingsVoiceSection: View {
    @Environment(AppServices.self) private var services
    @State private var enrollmentDate: Date?
    @State private var enrolling = false
    @State private var enrollTask: Task<Void, Never>?
    @State private var message: String?
    @State private var loadError: String?

    var body: some View {
        Section("My voice") {
            if let loadError {
                Text(loadError)
                    .font(.caption)
                    .cautionText()
                    .accessibilityIdentifier("settings-voice-storage-error")
                HStack {
                    Button("Try again") {
                        Task { await loadStatus() }
                    }
                    .accessibilityIdentifier("settings-voice-storage-retry")
                    Button("Delete stored voice identity", role: .destructive) {
                        Task { await deleteVoice() }
                    }
                    .accessibilityIdentifier("settings-voice-storage-reset")
                }
            } else if let enrollmentDate {
                LabeledContent(
                    "Enrolled voice",
                    value: enrollmentDate.formatted(
                        Date.FormatStyle(
                            date: .abbreviated,
                            time: .shortened,
                            locale: AppLanguage.current.locale)))
                Button("Delete my voice", role: .destructive) {
                    Task { await deleteVoice() }
                }
                .accessibilityIdentifier("settings-voice-delete")
            } else if enrolling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Recording 12 seconds — speak naturally…")
                }
            } else {
                Button {
                    startEnroll()
                } label: {
                    Label("Enroll my voice (12 s)", systemImage: "person.wave.2")
                }
                .accessibilityIdentifier("settings-voice-enroll")
            }
            Text(
                // One-line UI help text.
                // swiftlint:disable:next line_length
                "Lets Portavoz tag you as “Me” on any microphone. Only an encrypted voiceprint is kept; delete it any time."
            )
            .font(.caption)
            .foregroundStyle(.ink3)
            if let message {
                Text(message).font(.caption).foregroundStyle(.ink3)
            }
        }
        .task { await loadStatus() }
        .onDisappear {
            enrollTask?.cancel()
            enrollTask = nil
            enrolling = false
        }
    }

    private func startEnroll() {
        enrollTask?.cancel()
        enrolling = true
        enrollTask = Task { @MainActor in
            defer {
                enrolling = false
                enrollTask = nil
            }
            do {
                let voiceprint = try await services.recordAndEnrollLocalVoice(
                    seconds: 12,
                    mode: .echoCancelled)
                guard !Task.isCancelled else { return }
                enrollmentDate = voiceprint.createdAt
                loadError = nil
                message = L10n.text(
                    "Done: your interventions will be tagged as “Me” on any channel.")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = L10n.format(
                    "Could not enroll: %@",
                    UseCaseErrorMessages.describe(error))
            }
        }
    }

    private func deleteVoice() async {
        do {
            try await services.deleteLocalVoiceIdentity()
            enrollmentDate = nil
            loadError = nil
            message = L10n.text("Voiceprint and key deleted.")
        } catch {
            message = L10n.text(
                "Could not delete your voice. Nothing was reported as deleted; try again.")
        }
    }

    private func loadStatus() async {
        do {
            enrollmentDate = try await services.localVoiceIdentityStatus()?.createdAt
            loadError = nil
        } catch {
            enrollmentDate = nil
            loadError = L10n.text(
                "Your stored voice identity could not be opened. Nothing was changed.")
        }
    }
}
