import ApplicationKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

/// First-run guided setup (GAPS #6): why-local welcome, guided permissions,
/// model download with the hardware recommendation, and optional voice
/// enrollment. Shows once (`hasOnboarded`); existing libraries skip it
/// silently — their user already knows the app.
struct OnboardingView: View {
    @Environment(AppServices.self) private var services
    let onFinish: () -> Void

    @State private var step = 0
    @State private var micGranted = false
    @State private var calendarConnected = false
    @State private var providerRecommendation: LocalSummaryProviderRecommendation?
    @State private var freeDiskGB: Int?
    @State private var modelPreparation = OnboardingModelPreparation()
    @State private var enrolled = false
    @State private var enrollMessage: String?
    @State private var enrollment = VoiceEnrollmentRun()
    @State private var listen = FirstListenController()

    private let lastStep = 4

    var body: some View {
        // The sheet is as tall as the step, so a short step leaves no empty
        // band above the footer; a long one scrolls past the cap.
        VStack(spacing: 0) {
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(28)
            }
            footer
        }
        .frame(width: 520)
        .frame(maxHeight: 620)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            let discovery = await services.discoverLocalSummaryProviders()
            providerRecommendation = discovery.recommendation
            freeDiskGB = discovery.profile.freeDiskGB
        }
        .onChange(of: step) { previous, current in
            if previous == 0, current != 0 {
                listen.cancel()
            }
            if previous == lastStep, current != lastStep {
                cancelEnrollment()
            }
        }
        .interactiveDismissDisabled(enrollment.isRunning)
        .onDisappear {
            listen.cancel()
            cancelEnrollment()
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0: firstListen
        case 1: duringMeeting
        case 2: permissions
        case 3: models
        default: voice
        }
    }

    // MARK: - During the meeting

    /// Step 1 — what Portavoz does while you talk, in three lines and one
    /// example, so Apuntador, Radar and Automations are not a surprise later.
    private var duringMeeting: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("During the meeting")
                .pvDisplay(.title)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("onboarding-during-meeting")
            Text("Three things Portavoz does while you talk. Nothing runs without you.")
                .font(.title3)
                .foregroundStyle(.ink3)
            featureRow(
                symbol: PVSymbol.apuntador,
                title: L10n.text("Apuntador"),
                detail: L10n.text(
                    "Hears the questions the meeting asks you and drafts an answer from what was said.")
            ) {
                Toggle("", isOn: apuntadorBinding)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel(L10n.text("Apuntador"))
                    .accessibilityIdentifier("onboarding-apuntador-toggle")
            }
            featureRow(
                symbol: PVSymbol.radar,
                title: L10n.text("Radar"),
                detail: L10n.text(
                    "Turns “I’ll send it Friday” into a commitment you confirm, with its source.")
            ) { EmptyView() }
            featureRow(
                symbol: PVSymbol.automations,
                title: L10n.text("Automations"),
                detail: L10n.text(
                    "Offers a recap, an email draft or an export after the meeting. You review, then it runs.")
            ) { EmptyView() }
            exampleCard
        }
    }

    private var apuntadorBinding: Binding<Bool> {
        Binding(
            get: { services.recording.companionEnabled },
            set: { services.recording.companionEnabled = $0 })
    }

    private func featureRow<Trailing: View>(
        symbol: String, title: String, detail: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(PVDesign.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing()
        }
        .padding(10)
        .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
    }

    /// One Apuntador card the way it will look mid-meeting, so the first real
    /// one is recognised, not explained.
    private var exampleCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Example", systemImage: PVSymbol.apuntador)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PVDesign.accent)
            Text("They asked: “When do we ship the report?”")
                .font(.callout.weight(.semibold))
            Text("Friday, after the review — said at 12:40.")
                .font(.callout)
                .foregroundStyle(.ink3)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PVDesign.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).strokeBorder(PVDesign.accent.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding-example-card")
    }

    // MARK: - Steps

    /// Step 0 — the value proposition, demonstrated instead of described: the
    /// user says a sentence and watches Portavoz transcribe it live, on-device,
    /// before a single model has downloaded (6a-4).
    private var firstListen: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The identifier lives on the title, not the container: a container
            // `.accessibilityIdentifier` stamps ALL its descendants on macOS,
            // which would clobber the button's and caption's own ids.
            Text("Your first listen")
                .pvDisplay(.title)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("onboarding-first-listen")
            Text("Say a sentence, anything about your day. Portavoz transcribes it live.")
                .font(.title3)
                .foregroundStyle(.ink3)

            FirstListenWaveform(level: listen.level, active: listen.phase == .listening)
                .frame(height: 56)
                .padding(.vertical, 4)

            // Room for the tallest state (two caption lines and the result row),
            // so the sheet does not grow as you speak.
            firstListenBody
                .frame(minHeight: 100, alignment: .top)
        }
    }

    @ViewBuilder private var firstListenBody: some View {
        switch listen.phase {
        case .idle:
            Button {
                listen.start()
            } label: {
                Label("Listen for 10 seconds", systemImage: "mic.fill")
            }
            .controlSize(.large)
            .buttonStyle(.pvSecondary)
            .accessibilityIdentifier("onboarding-first-listen-button")
        case .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Warming up the on-device listener…").foregroundStyle(.ink3)
            }
        case .listening:
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.format("Listening… %d s", listen.secondsLeft))
                    .font(.callout).foregroundStyle(.ink3)
                captionCard(listen.hasCaption ? listen.caption : L10n.text("Go ahead, speak…"))
            }
        case .done:
            firstListenResult
        case .captionsUnavailable:
            VStack(alignment: .leading, spacing: 8) {
                PVStatusLabel("Got it.", status: .success)
                Text(MacOSTahoe.isRunning()
                    ? L10n.text("Live captions are unavailable right now. Recording still works.")
                    : L10n.text("Live captions in this preview need macOS Tahoe or later. Recording still works."))
                    .font(.caption).foregroundStyle(.ink3)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.callout).foregroundStyle(.ink3)
                Button("Try again") { listen.start() }
                    .buttonStyle(.pvSecondary)
                    .accessibilityIdentifier("onboarding-first-listen-retry")
            }
        }
    }

    private var firstListenResult: some View {
        VStack(alignment: .leading, spacing: 10) {
            if listen.hasCaption {
                captionCard(listen.caption)
            }
            HStack(spacing: 12) {
                if listen.hasCaption {
                    PVStatusLabel(L10n.format("%d words heard.", listen.wordCount), status: .success)
                } else {
                    PVStatusLabel("Got it.", status: .success)
                }
                Button("Listen again") { listen.start() }
                    .buttonStyle(.pvLink)
                    .accessibilityIdentifier("onboarding-first-listen-again")
            }
            .font(.caption)
        }
    }

    /// The caption shown the way live meetings show your voice: an amber card,
    /// so the "your voice is amber" language is taught here first.
    private func captionCard(_ text: String) -> some View {
        // The latest words win: a long answer keeps its tail, not its start.
        Text(text)
            .font(.title3)
            .lineLimit(2)
            .truncationMode(.head)
            .foregroundStyle(PVDesign.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(VoicePalette.me.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(VoicePalette.me.opacity(0.4), lineWidth: 1))
            .accessibilityIdentifier("onboarding-first-listen-caption")
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Permissions").pvDisplay(.title)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("onboarding-permissions")
            Text("Portavoz records locally; macOS asks for each permission once.")
                .foregroundStyle(.ink3)
            permissionRow(
                icon: "mic", title: L10n.text("Microphone"),
                detail: L10n.text("Your side of the meeting."),
                done: micGranted, action: requestMicrophone,
                actionLabel: L10n.text("Allow"))
            permissionRow(
                icon: "speaker.wave.2", title: L10n.text("System audio"),
                detail: L10n.text("The other participants. macOS will ask on your first recording."),
                done: false, action: nil, actionLabel: "")
            permissionRow(
                icon: PVSymbol.today, title: L10n.text("Calendar (optional)"),
                detail: L10n.text("Pre-meeting briefs and speaker name suggestions."),
                done: calendarConnected, action: requestCalendar,
                actionLabel: L10n.text("Connect"))
        }
        // The first listen already prompted for the mic — reflect that here.
        .onAppear {
            micGranted = services.microphonePermissionGranted
            calendarConnected = services.calendarAccessGranted
        }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("On-device models").pvDisplay(.title)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("Models download once (about 1 GB) and work offline.")
                .foregroundStyle(.ink3)
            modelPreparationStatus
            if let providerRecommendation {
                PVDivider()
                Label(
                    providerRecommendation.localizedHeadline,
                    systemImage: PVSymbol.generate)
                    .font(.callout.weight(.medium))
                ForEach(
                    providerRecommendation.localizedReasons(
                        builtInProfile: services.mlxModels.recommendedProfile(freeDiskGB: freeDiskGB)),
                    id: \.self
                ) { reason in
                    Text("• \(reason)").font(.caption).foregroundStyle(.ink3)
                }
                Text("You can change the summary engine anytime in Settings.")
                    .font(.caption).foregroundStyle(.ink3)
            }
        }
    }

    /// Whether the first-listen captured enough audio to enroll from directly
    /// (≥ 4 s), so the user needn't speak a second time.
    private var canReuseFirstListen: Bool {
        LocalVoiceSample(
            samples: listen.capturedSamples,
            sampleRate: listen.capturedSampleRate
        ).duration >= LocalVoiceSample.minimumEnrollmentDuration
    }

    private var voice: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your voice (optional)").pvDisplay(.title)
                .lineLimit(1).minimumScaleFactor(0.6)
            // Two-sentence explainer.
            // swiftlint:disable:next line_length
            Text("A short voice sample lets Portavoz tag your interventions as “Me” on any microphone or channel. You can enroll or redo it later in Settings.")
                .foregroundStyle(.ink3)
            if enrolled {
                HStack(spacing: 10) {
                    PVStatusIcon(.success)
                    Text("Voice enrolled").font(.callout)
                }
            } else if enrollment.isRunning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("One moment…").font(.callout).foregroundStyle(.ink3)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if canReuseFirstListen {
                        Button("Use my first listen") { enrollVoice(reusingFirstListen: true) }
                            .buttonStyle(.pvSecondary)
                            .accessibilityIdentifier("onboarding-voice-reuse")
                        Text("Reuses what you just said — no need to speak again.")
                            .font(.caption).foregroundStyle(.ink3)
                        Button("Record a fresh 12 seconds") { enrollVoice(reusingFirstListen: false) }
                            .buttonStyle(.pvSecondary)
                            .accessibilityIdentifier("onboarding-voice-record-fresh")
                    } else {
                        Button("Enroll my voice") { enrollVoice(reusingFirstListen: false) }
                            .buttonStyle(.pvSecondary)
                            .accessibilityIdentifier("onboarding-voice-enroll")
                    }
                }
            }
            if let enrollMessage {
                Text(enrollMessage).font(.caption).foregroundStyle(.ink3)
            }
        }
    }

    // MARK: - Chrome

    private var footer: some View {
        HStack {
            Button("Skip setup") { finish() }
                .buttonStyle(.plain)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier("onboarding-skip")
            Spacer()
            if step > 0 {
                Button("Back") { step -= 1 }
                    .buttonStyle(.pvSecondary)
                    .disabled(enrollment.isRunning)
                    .accessibilityIdentifier("onboarding-back")
            }
            Button(step == lastStep ? L10n.text("Start using Portavoz") : L10n.text("Continue")) {
                if step == lastStep { finish() } else { step += 1 }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.pvPrimary)
            .disabled(enrollment.isRunning)
            .accessibilityIdentifier("onboarding-continue")
        }
        .padding(20)
        .overlay(alignment: .top) { HomeSectionRule() }
    }

    private func permissionRow(
        icon: String, title: String, detail: String,
        done: Bool, action: (() -> Void)?, actionLabel: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(PVDesign.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.ink3)
            }
            Spacer()
            if done {
                PVStatusIcon(.success)
            } else if let action {
                Button(actionLabel, action: action)
                    .buttonStyle(.pvSecondary)
                    .controlSize(.small)
                    .accessibilityIdentifier("onboarding-permission-action-\(icon)")
            }
        }
        .padding(10)
        .pvCardSurface(cornerRadius: PVDesign.radiusSmall)
    }

    private var modelsStatus: String {
        if case .downloading(let status) = services.modelsState { return status }
        return L10n.text("Preparing models…")
    }

    // MARK: - Actions

    private func requestMicrophone() {
        Task { @MainActor in
            micGranted = await services.requestMicrophonePermission()
        }
    }

    private func requestCalendar() {
        Task { @MainActor in
            calendarConnected = await services.requestOnboardingCalendarAccess()
        }
    }

    private func downloadModels() {
        Task { @MainActor in
            await modelPreparation.prepare {
                if let result = OnboardingModelPreparation.disposableFixtureResult(
                    arguments: ProcessInfo.processInfo.arguments,
                    attempt: modelPreparation.attempt
                ) {
                    try result.get()
                } else {
                    try await services.loadEnginesIfNeeded()
                }
            }
        }
    }
}

/// A row of bars that breathe with the microphone level — the onboarding
/// first-listen's visual heartbeat. Idle bars pulse gently; while listening
/// they rise with the captured level and glow in the user's amber. Under
/// Reduce Motion idle bars hold still and live bars move only on samples.
struct FirstListenWaveform: View {
    /// Keeps idle bars at 3:1 against paper in both appearances.
    nonisolated static let idleOpacity = 0.75

    let level: Double
    let active: Bool

    nonisolated static let barCount = 27

    var body: some View {
        // Live bars follow the level, so only the idle ripple needs frames.
        PVAnimationTimeline(paused: active) { phase in bars(phase: phase) }
            .accessibilityHidden(true)
    }

    private func bars(phase: Double?) -> some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<Self.barCount, id: \.self) { index in
                Capsule()
                    .fill(active ? VoicePalette.me : PVDesign.ink3.opacity(Self.idleOpacity))
                    .frame(width: 4, height: Self.height(index, level: level, active: active, phase: phase))
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// A gentle idle ripple (flat without a `phase`), plus the live level
    /// shaped into a soft hill so the middle bars react most.
    nonisolated static func height(_ index: Int, level: Double, active: Bool, phase: Double?) -> CGFloat {
        let idle = phase.map { 0.5 + 0.5 * sin($0 * 2 + Double(index) * 0.5) } ?? 0.5
        let bell = sin(Double(index) / Double(barCount - 1) * .pi)
        let amplitude = active ? (0.2 + level * bell) : (0.10 + 0.06 * idle)
        return CGFloat(8 + amplitude * 40)
    }
}

private extension OnboardingView {
    /// Voiceprint enrollment → saved; each fresh diarization session samples
    /// it without reloading the reusable Core ML weights. `reusingFirstListen`
    /// skips the second recording and derives the print from the 10 s the user
    /// already spoke in step 0 (6a-4).
    func enrollVoice(reusingFirstListen: Bool) {
        enrollMessage = nil
        enrollment.start {
            do {
                if reusingFirstListen {
                    _ = try await services.enrollLocalVoice(from: LocalVoiceSample(
                        samples: listen.capturedSamples,
                        sampleRate: listen.capturedSampleRate))
                } else {
                    _ = try await services.recordAndEnrollLocalVoice(
                        seconds: 12,
                        mode: .raw)
                }
                guard !Task.isCancelled else { return }
                enrolled = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                enrollMessage = L10n.format("Could not enroll: %@", UseCaseErrorMessages.describe(error))
            }
        }
    }

    func cancelEnrollment() {
        enrollment.cancel()
    }

    func finish() {
        listen.cancel()
        cancelEnrollment()
        onFinish()
    }

    @ViewBuilder var modelPreparationStatus: some View {
        switch modelPreparation.phase {
        case .ready:
            PVStatusLabel("Models ready", status: .success)
                .accessibilityIdentifier("onboarding-models-ready")
        case .preparing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                // On the text, not the container: a container identifier
                // stamps every descendant on macOS.
                Text(modelsStatus).font(.callout).foregroundStyle(.ink3)
                    .accessibilityIdentifier("onboarding-models-preparing")
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 10) {
                Text(failure.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-models-error")
                HStack {
                    Button("Try again") { downloadModels() }
                        .buttonStyle(.pvSecondary)
                        .accessibilityIdentifier("onboarding-models-retry")
                    Button("Continue without models") { step += 1 }
                        .buttonStyle(.pvSecondary)
                        .accessibilityIdentifier("onboarding-models-continue-without")
                }
                Text("You can still record audio. Transcription will be available after the models are ready.")
                    .font(.caption).foregroundStyle(.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .idle:
            HStack(spacing: 10) {
                Button("Download now") { downloadModels() }
                    .buttonStyle(.pvSecondary)
                    .accessibilityIdentifier("onboarding-models-download")
                Text("Or skip — they download on your first recording.")
                    .font(.caption).foregroundStyle(.ink3)
            }
        }
    }
}
