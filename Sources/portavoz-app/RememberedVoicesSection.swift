import ApplicationKit
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Controls whether strong remembered-voice matches rename speakers
/// automatically before summary. Off by default on fresh installations;
/// preserved as on for existing installations that already have a gallery.
enum VoiceAutoNamingPreference {
    static let key = "autoNameSpeakersByVoice"

    /// Decides the initial value once, so neither saving a first voice nor
    /// deleting the last one changes it later.
    static func latchIfUnset(
        defaults: UserDefaults = .standard,
        existingVoiceGalleryExists: Bool
    ) {
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(existingVoiceGalleryExists, forKey: key)
    }

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: key)
    }
}

/// Settings section: voices of OTHER participants the user explicitly
/// asked to remember (D8: stricter rules than "My voice" — see
/// the encrypted voice gallery).
struct RememberedVoicesSection: View {
    @Environment(AppServices.self) private var services
    @State private var voices: [RememberedVoiceSummary] = []
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @State private var autoNameByVoice = false
    @State private var consentingVoice: RememberedVoiceSummary?
    @State private var forgettingVoice: RememberedVoiceSummary?
    @State private var isMutating = false

    var body: some View {
        Section("Remembered voices") {
            Toggle("Name speakers automatically by voice", isOn: autoNameBinding)
                .accessibilityIdentifier("settings-remembered-voices-auto-name")
            if !hasLoaded {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            } else {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .cautionText()
                        .accessibilityIdentifier("settings-remembered-voices-error")
                    HStack {
                        Button("Try again") {
                            Task { await reload() }
                        }
                        .accessibilityIdentifier("settings-remembered-voices-retry")
                        Button("Forget all voices", role: .destructive) {
                            removeAll()
                        }
                        .disabled(isMutating)
                        .accessibilityIdentifier("settings-remembered-voices-delete-all")
                    }
                }
                ForEach(voices) { voice in
                    voiceRow(voice)
                }
                if errorMessage == nil, !voices.isEmpty {
                    Button("Forget all voices", role: .destructive) {
                        removeAll()
                    }
                    .disabled(isMutating)
                    .accessibilityIdentifier("settings-remembered-voices-delete-all")
                }
                Text(
                    // One-line UI help text.
                    "When off, remembered voices appear only as name suggestions. Right-click a voice to forget it."
                )
                .font(.caption)
                .foregroundStyle(.ink3)
            }
        }
        .sheet(item: $consentingVoice) { voice in
            RememberVoiceConsentSheet(
                name: voice.name,
                confirm: { consent in
                    consentingVoice = nil
                    confirmConsent(voice.id, consent: consent)
                },
                cancel: { consentingVoice = nil })
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .tint(PVDesign.controlTint)
                .presentationBackground(PVDesign.paper)
        }
        .confirmationDialog(
            L10n.format("Forget %@?", forgettingVoice?.name ?? ""),
            isPresented: Binding(
                get: { forgettingVoice != nil },
                set: { if !$0 { forgettingVoice = nil } }),
            titleVisibility: .visible,
            presenting: forgettingVoice
        ) { voice in
            Button(L10n.format("Forget %@", voice.name), role: .destructive) {
                remove(voice.id)
            }
            .accessibilityIdentifier("settings-remembered-voice-forget-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("settings-remembered-voice-forget-cancel")
        }
        .task {
            autoNameByVoice = VoiceAutoNamingPreference.isEnabled()
            await reload()
        }
    }

    private var autoNameBinding: Binding<Bool> {
        Binding(
            get: { autoNameByVoice },
            set: { newValue in
                autoNameByVoice = newValue
                guard !services.usesTemporaryMeetingStore else { return }
                VoiceAutoNamingPreference.setEnabled(newValue)
            })
    }

    @ViewBuilder
    private func voiceRow(_ voice: RememberedVoiceSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                LabeledContent(
                    voice.name,
                    value: voice.createdAt.formatted(
                        Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.current.locale))
                )
                forgetVoiceButton(for: voice)
            }
            HStack(spacing: 8) {
                let expiringSoon = voice.isExpiringSoon()
                if !voice.hasRecordedConsent {
                    Text("Consent not recorded")
                        .font(.caption2)
                        .cautionText()
                        .accessibilityIdentifier("settings-remembered-voice-unconsented-\(voice.name)")
                }
                if !voice.hasRecordedConsent || expiringSoon {
                    Button("Confirm consent") {
                        consentingVoice = voice
                    }
                    .font(.caption2.weight(.medium))
                    .buttonStyle(.pvLink)
                    .padding(.vertical, 2)
                    .disabled(isMutating)
                    .accessibilityLabel(L10n.format("Confirm consent for %@", voice.name))
                    .accessibilityIdentifier("settings-remembered-voice-confirm-\(voice.name)")
                }
                if let expiresAt = voice.expiresAt {
                    let formatted = expiresAt.formatted(
                        Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.current.locale))
                    if expiringSoon {
                        Text(L10n.format("Expires soon (%@)", formatted))
                            .font(.caption2)
                            .cautionText()
                            .accessibilityIdentifier("settings-remembered-voice-expiring-\(voice.name)")
                    } else {
                        Text(L10n.format("Expires %@", formatted))
                            .font(.caption2)
                            .foregroundStyle(.ink3)
                    }
                }
            }
        }
        .accessibilityAction(named: L10n.format("Forget %@", voice.name)) {
            forgettingVoice = voice
        }
        .contextMenu {
            Button(L10n.format("Forget %@", voice.name), role: .destructive) {
                forgettingVoice = voice
            }
        }
    }

    private func forgetVoiceButton(for voice: RememberedVoiceSummary) -> some View {
        Button(role: .destructive) {
            forgettingVoice = voice
        } label: {
            Image(systemName: "trash")
                .font(.caption)
                .foregroundStyle(PVDesign.caution)
                .frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .contentShape(.focusEffect, Circle())
        .disabled(isMutating)
        .help(L10n.format("Forget %@", voice.name))
        .accessibilityLabel(L10n.format("Forget %@", voice.name))
        .accessibilityIdentifier("settings-remembered-voice-forget-\(voice.name)")
    }

    private func reload() async {
        defer { hasLoaded = true }
        do {
            voices = try await services.rememberedVoiceSummaries()
            errorMessage = nil
        } catch {
            errorMessage = L10n.text(
                "Stored remembered voices could not be opened. Nothing was changed.")
        }
    }

    private func confirmConsent(_ id: UUID, consent: VoiceConsent) {
        guard !isMutating else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                let found = try await services.confirmRememberedVoiceConsent(id: id, consent: consent)
                await reload()
                if !found, errorMessage == nil {
                    errorMessage = L10n.text("That voice is no longer saved. It expired or was forgotten.")
                }
            } catch {
                errorMessage = L10n.text(
                    "Stored remembered voices could not be opened. Nothing was changed.")
            }
        }
    }

    private func remove(_ id: UUID) {
        guard !isMutating else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await services.removeRememberedVoice(id: id)
                await reload()
            } catch {
                errorMessage = L10n.text(
                    "Stored remembered voices could not be opened. Nothing was changed.")
            }
        }
    }

    private func removeAll() {
        guard !isMutating else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await services.removeAllRememberedVoices()
                voices = []
                errorMessage = nil
            } catch {
                errorMessage = L10n.text(
                    "Could not delete all remembered voices. Nothing was reported as deleted; try again.")
            }
        }
    }
}

/// Explicit consent & retention confirmation before storing another
/// participant's voiceprint in the local encrypted gallery.
struct RememberVoiceConsentSheet: View {
    let name: String
    let confirm: @MainActor (VoiceConsent) -> Void
    let cancel: @MainActor () -> Void

    @State private var consentConfirmed = false
    @State private var retention: VoiceConsentRetention = .twelveMonths

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.format("Remember %@’s voice?", name))
                .font(.headline)
            Toggle(
                "This person knows their voice will be saved on this Mac",
                isOn: $consentConfirmed
            )
            .accessibilityIdentifier("voice-consent-checkbox")
            Picker("Keep voice for", selection: $retention) {
                Text("6 months").tag(VoiceConsentRetention.sixMonths)
                Text("12 months").tag(VoiceConsentRetention.twelveMonths)
                Text("No expiry").tag(VoiceConsentRetention.noExpiry)
            }
            .accessibilityIdentifier("voice-consent-retention")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.pvSecondary)
                    .accessibilityIdentifier("voice-consent-cancel")
                Button("Remember voice") {
                    let now = Date()
                    confirm(VoiceConsent(confirmedAt: now, expiresAt: retention.expiryDate(from: now)))
                }
                .buttonStyle(.pvPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!consentConfirmed)
                .accessibilityIdentifier("voice-consent-confirm")
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
