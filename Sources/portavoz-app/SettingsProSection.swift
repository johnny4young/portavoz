import AppKit
import PortavozCore
import SwiftUI

/// Settings › Pro: plan status, 5-meeting taste meter, Polar license activation,
/// anonymous Mac label, and device deactivation.
struct SettingsProSection: View {
    @Environment(AppServices.self) private var services
    @State private var licenseKeyInput = ""
    @State private var confirmingDeactivate = false

    private var model: ProEntitlementModel { services.proEntitlement }

    var body: some View {
        Group {
            Section("Your plan") {
                statusRow
                if model.status == .unread, model.errorMessage != nil {
                    feedbackMessages
                    Button("Try again") {
                        Task { @MainActor in
                            await model.revalidate(force: true)
                        }
                    }
                    .buttonStyle(.pvSecondary)
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("settings-pro-retry-unread")
                }
                // The license UI follows the license itself, even under the early-user floor.
                if !model.status.isPro, model.status != .unread {
                    tasteMeter
                    HStack(spacing: 10) {
                        if model.needsRenewal {
                            Button {
                                openCheckout()
                            } label: {
                                Label("Renew Portavoz Pro", systemImage: PVSymbol.retry)
                            }
                            .buttonStyle(.pvPrimary)
                            .accessibilityIdentifier("settings-pro-renew")
                        } else if !model.holdsLicense {
                            Button {
                                openCheckout()
                            } label: {
                                Label("Buy Portavoz Pro", systemImage: "cart")
                            }
                            .buttonStyle(.pvPrimary)
                            .accessibilityIdentifier("settings-pro-buy")
                        }

                        Button("Compare Free & Pro…") {
                            model.openPaywall(for: nil, host: .settings)
                        }
                        .buttonStyle(.pvSecondary)
                        .accessibilityIdentifier("settings-pro-upgrade")
                    }
                    .padding(.top, 2)
                }
            }

            if let record = model.status.activationRecord {
                activeLicenseSection(record)
                // A renewed key reuses this Mac's activation.
                if model.needsRenewal { activateKeySection }
            } else if model.status != .unlockedBuild, model.status != .unread {
                activateKeySection
            }
        }
        .confirmationDialog(
            "Deactivate this Mac?",
            isPresented: $confirmingDeactivate,
            titleVisibility: .visible
        ) {
            Button("Deactivate this Mac", role: .destructive) {
                Task { @MainActor in
                    _ = await model.deactivateCurrentDevice()
                }
            }
            .accessibilityIdentifier("settings-pro-deactivate-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            if model.updatesHaveEnded {
                Text(
                    // swiftlint:disable:next line_length
                    "Your year of updates has ended, and Polar may not activate this key again. Deactivating ends Pro on this Mac until you renew."
                )
            } else {
                Text(
                    // One-line dialog message.
                    // swiftlint:disable:next line_length
                    "This frees this Mac's activation slot so you can use your key on another Mac. Your local meetings stay here."
                )
            }
        }
        .task { await model.revalidate() }
    }

    private var statusRow: some View {
        HStack(alignment: .top, spacing: 12) {
            PVStatusIcon(statusIndicator)
                .font(.title2)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.planSummaryText)
                        .font(.headline)
                        .accessibilityIdentifier("settings-pro-status")
                    if model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(L10n.text("Updating license status"))
                    }
                }
                Text(statusDetail)
                    .font(.caption)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(
                        model.earlyUserGrantText == nil ? "settings-pro-detail" : "settings-pro-early-user")
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var tasteMeter: some View {
        if let (used, limit) = tasteUsage, limit > 0 {
            HStack(spacing: 6) {
                ForEach(0..<limit, id: \.self) { index in
                    Capsule()
                        .fill(index < used ? PVDesign.ink : PVDesign.line2)
                        .frame(height: 5)
                }
            }
            .accessibilityHidden(true)
            .padding(.vertical, 2)
        }
    }

    private var tasteUsage: (Int, Int)? {
        switch model.status {
        case .free(let used, let limit), .renewalRequired(_, let used, let limit): (used, limit)
        case .unlockedBuild, .unread, .pro, .offlineGraceExpired, .earlyUserGrant: nil
        }
    }

    private var activateKeySection: some View {
        Section("License key") {
            HStack(spacing: 8) {
                TextField("Paste Polar license key", text: $licenseKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .disabled(model.isBusy)
                    .onSubmit { submitActivation() }
                    .accessibilityIdentifier("settings-pro-key-field")

                Button("Activate") {
                    submitActivation()
                }
                .buttonStyle(.pvPrimary)
                .disabled(
                    model.isBusy
                        || licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("settings-pro-activate")
            }

            Text("Sends only your license key and an anonymous Mac label to Polar on activation and every 7 days.")
                .font(.caption)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier("settings-pro-privacy-note")

            feedbackMessages
        }
    }

    private func activeLicenseSection(_ record: LicenseActivationRecord) -> some View {
        Section("This Mac") {
            LabeledContent("Device label") {
                Text(verbatim: record.instanceLabel)
                    .font(.body.monospaced())
                    .foregroundStyle(PVDesign.ink2)
                    .accessibilityIdentifier("settings-pro-device-label")
            }
            LabeledContent("License key") {
                Text(verbatim: record.maskedLicenseKey)
                    .font(.body.monospaced())
                    .foregroundStyle(.ink3)
            }
            if let coveredUntil = model.updatesCoveredUntil {
                LabeledContent("Updates included until") {
                    Text(verbatim: Self.formatAbbreviatedDate(coveredUntil))
                        .foregroundStyle(.ink3)
                        .accessibilityIdentifier("settings-pro-updates-until")
                }
            }
            LabeledContent("Last verified") {
                Text(verbatim: Self.formatAbbreviatedDate(record.lastValidatedAt))
                    .foregroundStyle(.ink3)
            }

            HStack(spacing: 10) {
                Button("Verify now") {
                    Task { @MainActor in
                        await model.revalidate(force: true)
                    }
                }
                .buttonStyle(.pvSecondary)
                .disabled(model.isBusy)
                .accessibilityIdentifier("settings-pro-verify")

                Spacer()

                Button("Deactivate this Mac", role: .destructive) {
                    confirmingDeactivate = true
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("settings-pro-deactivate")
            }

            // Renewal also shows the key field, which carries the feedback once.
            if !model.needsRenewal {
                feedbackMessages
            }
        }
    }

    @ViewBuilder
    private var feedbackMessages: some View {
        if let error = model.errorMessage {
            Text(verbatim: error)
                .font(.caption)
                .cautionText()
                .accessibilityIdentifier("settings-pro-error")
        } else if let info = model.infoMessage {
            Text(verbatim: info)
                .font(.caption)
                .foregroundStyle(PVDesign.green)
                .accessibilityIdentifier("settings-pro-info")
        }
    }

    private var statusIndicator: PVStatus {
        switch model.status {
        case .pro, .unlockedBuild, .earlyUserGrant:
            .success
        case .offlineGraceExpired, .renewalRequired:
            .warning
        case .unread:
            PVStatus(tone: .quiet, symbol: "key")
        case .free:
            PVStatus(tone: .quiet, symbol: "star.circle")
        }
    }

    private var statusDetail: String {
        switch model.status {
        case .unlockedBuild:
            L10n.text("This copy was built without license checks, so every Pro feature is on.")
        case .unread:
            L10n.text("Pro features stay available while Portavoz reads your license from Keychain.")
        case .pro(let record, _):
            if let coveredUntil = record.expiresAt {
                L10n.format(
                    // swiftlint:disable:next line_length
                    "Perpetual license · Updates included until %@ · Versions released by then keep Pro · Revalidates with Polar every 7 days with 30-day offline grace.",
                    Self.formatLongDate(coveredUntil))
            } else {
                // swiftlint:disable:next line_length
                L10n.text("Perpetual license · 1 year of included updates · Revalidates every 7 days with 30-day offline grace.")
            }
        case .renewalRequired:
            if let ended = model.updatesCoveredUntil {
                L10n.format(
                    // swiftlint:disable:next line_length
                    "Your updates ended on %@ and this version came out later. Renew to use Pro here; earlier versions keep it.",
                    Self.formatLongDate(ended))
            } else {
                L10n.text("Your updates have ended and this version came out later. Renew to use Pro here.")
            }
        case .earlyUserGrant:
            model.earlyUserGrantText ?? ""
        case .offlineGraceExpired:
            L10n.text("Connect to the internet and verify this Mac to resume Pro features.")
        case .free:
            // swiftlint:disable:next line_length
            L10n.text("Recording, transcription, speaker separation, playback, exact search, basic summaries, and exports stay free forever.")
        }
    }

    private func submitActivation() {
        let key = licenseKeyInput
        Task { @MainActor in
            let activated = await model.activate(licenseKey: key)
            if activated {
                licenseKeyInput = ""
            }
        }
    }

    private func openCheckout() {
        NSWorkspace.shared.open(model.checkoutURL)
    }

    private static func formatLongDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: AppLanguage.current.locale))
    }

    private static func formatAbbreviatedDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.current.locale))
    }
}
