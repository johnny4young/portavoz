import AppKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

/// Native upgrade & key activation sheet for Portavoz Pro.
/// Presents the price (the Early Adopter offer only until it ends), perpetual license terms,
/// the Polar checkout button, and direct key activation.
struct ProPaywallSheet: View {
    let model: ProEntitlementModel
    let feature: ProFeature?
    let onDismiss: () -> Void

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var licenseKeyInput = ""

    private static let includedFeatures: [ProFeature] = [
        .liveApuntador,
        .liveTranslation,
        .crossMeetingAsk,
        .automaticRecipes,
        .developerIntegrations,
        .crossMacSync
    ]

    private var presentation: ProPaywallPresentation {
        ProPaywallPresentation(status: model.status, feature: feature)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if presentation.showsPricingCard { pricingCard }
            featureList
            // Someone who already holds a key verifies or renews it instead of buying again.
            if !model.holdsLicense || model.needsRenewal { actionArea }
            PVDivider()
            if model.status.activationRecord == nil {
                activationArea
            } else if model.needsRenewal {
                renewalArea
            } else {
                verificationArea
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(PVDesign.paper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pro-paywall-sheet")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Portavoz Pro")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(PVDesign.ink)
                Text(verbatim: presentation.subtitle)
                    .font(.callout)
                    .foregroundStyle(PVDesign.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paywall-subtitle")
            }
            Spacer(minLength: 8)
            Button {
                onDismiss()
            } label: {
                let borderWidth: CGFloat = colorSchemeContrast == .increased ? 1 : 0.5
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PVDesign.ink2)
                    .frame(width: 24, height: 24)
                    .background(PVDesign.chipOfferBg, in: Circle())
                    .overlay { Circle().strokeBorder(PVDesign.line2, lineWidth: borderWidth) }
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .contentShape(.focusEffect, Circle())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(L10n.text("Close"))
            .accessibilityIdentifier("paywall-dismiss-button")
        }
    }

    private var isEarlyAdopter: Bool { ProPricing.isEarlyAdopter(at: .now) }

    private var pricingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: ProPricing.currentPrice(at: .now))
                    .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(PVDesign.ink)
                    .accessibilityIdentifier("paywall-price")
                if isEarlyAdopter {
                    Text(verbatim: ProPricing.regularPrice)
                        .font(.title3.monospacedDigit())
                        .strikethrough()
                        .foregroundStyle(PVDesign.ink3)
                        .accessibilityLabel(L10n.format("Regular price %@", ProPricing.regularPrice))
                        .accessibilityIdentifier("paywall-regular-price")
                    Text("Early Adopter")
                        .foregroundStyle(PVDesign.youInk)
                        .pvPill(PVDesign.youBg)
                }
                Spacer(minLength: 0)
            }
            Text("Perpetual license + 1 year of included updates")
                .font(.callout.weight(.medium))
                .foregroundStyle(PVDesign.ink)
            Text(isEarlyAdopter
                ? L10n.text("Early Adopter price through March 15, 2027 · Optional renewal after 12 months")
                : L10n.text("Optional renewal after 12 months"))
                .font(.caption)
                .foregroundStyle(PVDesign.ink3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pvCardSurface(cornerRadius: PVDesign.radiusCard)
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Self.includedFeatures, id: \.self) { item in
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PVDesign.green)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(ProEntitlementModel.featureTitle(item))
                        .font(.callout)
                        .foregroundStyle(PVDesign.ink)
                }
            }
        }
    }

    private var actionArea: some View {
        HStack(spacing: 10) {
            Button {
                NSWorkspace.shared.open(model.checkoutURL)
            } label: {
                Label(
                    L10n.format(
                        model.needsRenewal ? "Renew Portavoz Pro — %@" : "Buy Portavoz Pro — %@",
                        ProPricing.currentPrice(at: .now)),
                    systemImage: "arrow.up.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.pvPrimary)
            .controlSize(.large)
            .accessibilityIdentifier("paywall-buy-button")
        }
    }

    private var activationArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Already have a license key?")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PVDesign.ink2)

            HStack(spacing: 8) {
                TextField("Paste Polar license key", text: $licenseKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .disabled(model.isBusy)
                    .onSubmit { submitActivation() }
                    .accessibilityIdentifier("paywall-key-field")

                Button("Activate") {
                    submitActivation()
                }
                .buttonStyle(.pvSecondary)
                .disabled(
                    model.isBusy
                        || licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("paywall-activate-button")
            }

            ProLicensePrivacyNote()

            errorText
        }
    }

    /// The key's updates ended before this version came out; a renewed key reuses this Mac's seat.
    private var renewalArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.updatesCoveredUntil.map {
                L10n.format(
                    "Your updates ended on %@ and this version came out later. Renew to use Pro here.",
                    $0.formatted(Date.FormatStyle(
                        date: .long,
                        time: .omitted,
                        locale: AppLanguage.current.locale)))
            } ?? L10n.text("Your updates have ended and this version came out later. Renew to use Pro here."))
                .font(.callout)
                .foregroundStyle(PVDesign.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall-renewal-notice")
            activationArea
        }
    }

    /// This Mac already holds a seat, so a second activation could hit the key's limit.
    private var verificationArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = presentation.verificationNotice {
                Text(verbatim: notice)
                    .font(.callout)
                    .foregroundStyle(PVDesign.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paywall-offline-grace-notice")
            }
            Button("Verify now") {
                Task { @MainActor in
                    await model.revalidate(force: true)
                    if model.isPro { onDismiss() }
                }
            }
            .buttonStyle(.pvSecondary)
            .disabled(model.isBusy)
            .accessibilityIdentifier("paywall-verify-button")

            errorText
        }
    }

    @ViewBuilder
    private var errorText: some View {
        if let error = model.errorMessage {
            Text(verbatim: error)
                .font(.caption)
                .cautionText()
                .accessibilityIdentifier("paywall-error")
        }
    }

    private func submitActivation() {
        let key = licenseKeyInput
        Task { @MainActor in
            let activated = await model.activate(licenseKey: key)
            if activated {
                licenseKeyInput = ""
                onDismiss()
            }
        }
    }
}

extension View {
    func proPaywallSheet(
        model: ProEntitlementModel,
        host: ProEntitlementModel.PaywallHost
    ) -> some View {
        sheet(item: Binding(
            get: { model.paywallRequest?.host == host ? model.paywallRequest : nil },
            set: { newValue in
                if newValue == nil, model.paywallRequest?.host == host {
                    model.dismissPaywall()
                }
            }
        )) { request in
            ProPaywallSheet(
                model: model,
                feature: request.feature,
                onDismiss: { model.dismissPaywall() })
                .portavozLocalized()
                .portavozSurfaceAppearance()
                .tint(PVDesign.controlTint)
                .presentationBackground(PVDesign.paper)
        }
    }
}

/// The one-time early-user notices: Pro is free until the cutoff, and, once, that it has ended.
struct ProEarlyUserNoticeSheet: View {
    let model: ProEntitlementModel

    var body: some View {
        HStack(alignment: .top, spacing: PVDesign.space3) {
            Image(systemName: "star.circle")
                .font(.title)
                .foregroundStyle(PVDesign.ink2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: model.earlyUserNoticeTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(PVDesign.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(
                        model.earlyUserNotice == .ended ? "pro-early-user-ended-notice" : "pro-early-user-notice")
                Text(verbatim: model.earlyUserNoticeDetail)
                    .font(.callout)
                    .foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("OK", action: model.dismissEarlyUserNotice)
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.pvSecondary)
                .controlSize(.small)
                .accessibilityIdentifier("pro-early-user-notice-dismiss")
        }
        .padding(PVDesign.space4)
        .frame(width: 460)
    }
}

extension View {
    /// Waits while `deferred` holds, such as onboarding or another notice on the same window.
    func proEarlyUserNotice(model: ProEntitlementModel, hostID: UUID, deferred: Bool) -> some View {
        onAppear { model.registerEarlyUserNoticeHost(hostID) }
            .onDisappear { model.unregisterEarlyUserNoticeHost(hostID) }
            .sheet(isPresented: Binding(
                get: { model.showsEarlyUserNotice(in: hostID, deferred: deferred) },
                set: { if !$0 { model.dismissEarlyUserNotice() } }
            )) {
                ProEarlyUserNoticeSheet(model: model)
                    .onAppear { model.earlyUserNoticeDidAppear() }
                    .portavozLocalized()
                    .portavozSurfaceAppearance()
                    .tint(PVDesign.controlTint)
                    .presentationBackground(PVDesign.paper)
            }
    }
}

/// A main window shows one launch sheet at a time: onboarding goes first, and an early-user notice
/// already on screen keeps the others waiting until it is dismissed.
enum LaunchSheetOrder {
    static func showsOnboarding(requested: Bool, earlyUserNoticeOnScreen: Bool) -> Bool {
        requested && !earlyUserNoticeOnScreen
    }

    static func showsLaunchNotice(requested: Bool, onboardingRequested: Bool, earlyUserNoticeOnScreen: Bool) -> Bool {
        requested && !onboardingRequested && !earlyUserNoticeOnScreen
    }
}

/// What a license call sends, shown wherever a key is entered.
struct ProLicensePrivacyNote: View {
    var body: some View {
        // swiftlint:disable:next line_length
        Text("License activation, checks and deactivation send Polar only your key, an anonymous Mac label and Polar IDs.")
            .font(.caption)
            .foregroundStyle(PVDesign.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("pro-license-privacy-note")
    }
}

@MainActor
struct ProPaywallPresentation: Equatable {
    let showsPricingCard: Bool
    let subtitle: String
    let verificationNotice: String?

    init(status: ProPlanStatus, feature: ProFeature?) {
        if case .offlineGraceExpired = status {
            showsPricingCard = false
            subtitle = feature.map {
                L10n.format(
                    "%@ needs your Portavoz Pro license verified online to resume.",
                    ProEntitlementModel.featureTitle($0))
            } ?? L10n.text("Verify your Portavoz Pro license online to resume Pro features.")
            verificationNotice = L10n.text(
                // swiftlint:disable:next line_length
                "Your 30-day offline grace period ended. Connect to the internet and verify this Mac to keep using Pro.")
        } else {
            showsPricingCard = true
            subtitle = feature.map {
                L10n.format(
                    "%@ requires Portavoz Pro after your 5 free Pro taste meetings.",
                    ProEntitlementModel.featureTitle($0))
            } ?? L10n.text("Recording, transcription, playback, search, and exports remain free forever.")
            verificationNotice = nil
        }
    }
}
