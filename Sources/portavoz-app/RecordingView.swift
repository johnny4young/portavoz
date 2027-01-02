import AppKit
import ApplicationKit
import IntelligenceKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

/// Live recording: timer, streaming captions, then the processing states
/// until the meeting lands in the library.
struct RecordingView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.openSettings) private var openSettings
    @Binding var route: Route?
    /// Calendar event this recording came from (brief's "Record this
    /// meeting") — nil for a blank recording.
    let event: UpcomingEvent?
    /// Recovery routing reuses the exact failure UI but must never trigger a
    /// new capture merely because SwiftUI constructed the destination.
    let startsAutomatically: Bool
    /// Shared with the menu bar and the HUD (AppServices): the session
    /// must be visible and stoppable from outside this view.
    private var controller: RecordingController { services.recording }
    /// Compact floating HUD (GAPS #4): recording without the full window.
    @State private var hud = RecordingHUDController()
    /// One-tap dismiss for the "no incoming audio" nudge (in-person meetings
    /// legitimately have a silent system channel).
    @State private var systemWarningDismissed = false
    /// A hard-limited call may remain usable, so the quality warning is
    /// dismissable without changing or attenuating captured audio.
    @State private var clippingWarningDismissed = false
    /// The apps the user dismissed the "capturing app directly" note for, so
    /// an app that joins later shows it again.
    @State private var acknowledgedTappedApps: [String] = []
    /// Where the user put the divider between the captions and the assist
    /// area, kept across recordings.
    @AppStorage("recording.assist.fraction")
    private var assistFraction = RecordingAssistLayout.defaultFraction
    /// The fraction the current divider drag started from.
    @State private var dividerAnchor: Double?
    /// Whether an answer engine exists for Apuntador, resolved from the same
    /// validated capability that builds the provider client.
    @State private var apuntadorAnswersAvailable = false
    /// The fraction being dragged right now. `@AppStorage` is written once, on
    /// release: writing it per frame put a `UserDefaults` round trip and a full
    /// `RecordingView` invalidation — captions re-projected and all — into every
    /// tick of the gesture.
    @State private var draggingFraction: Double?
    /// The stage's size: its width puts the panel beside the voices, its height folds voice rows.
    @State private var stageSize: CGSize = .zero
    /// What the divider's drag divides: the stage under the voices and the strip.
    @State private var voicesHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 16) {
            switch controller.phase {
            case .idle, .preparing:
                Spacer()
                ProgressView()
                Text(preparingText)
                    .foregroundStyle(.ink3)
                Spacer()

            case .recording:
                // The stage: controls, the clock beside the meeting, who is
                // talking, then the captions above the assist area.
                RecordingToolbar(
                    controller: controller,
                    onCompact: enterCompactMode)
                RecordingStageHero(controller: controller, onStop: stop)
                RecordingStatusStrip(notices: notices)
                RecordingInputStatusView(controller: controller)
                RecordingSignalStrip(controller: controller)
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .onGeometryChange(for: CGSize.self) {
                        CGSize(width: $0.size.width.rounded(), height: $0.size.height.rounded())
                    } action: { stageSize = $0 }
                RecordingStageFooter(controller: controller)

            case .processing(let step):
                Spacer()
                ProgressView()
                Text(step).foregroundStyle(.ink3)
                Spacer()

            case .done(let meetingID):
                Color.clear.onAppear {
                    // Flag this as just-recorded so the detail can offer the
                    // post-meeting mirror (6a-2) once, if the user opted in.
                    services.justRecorded = meetingID
                    route = .meeting(meetingID)
                    // Release the shared session so the NEXT "New recording"
                    // starts fresh instead of bouncing back to this meeting.
                    controller.readyForNextSession()
                }

            case .failed(let message):
                Spacer()
                ContentUnavailableView {
                    Label("Something went wrong", systemImage: PVSymbol.error)
                        .accessibilityIdentifier("recording-failure")
                } description: {
                    VStack(spacing: 8) {
                        Text(message)
                        if let context = controller.failureContext {
                            Text(L10n.format("Error reference: %@", context.code))
                                .font(.caption.monospaced())
                                .foregroundStyle(.ink3)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("recording-failure-reference")
                        }
                    }
                } actions: {
                    if controller.hasPendingInputStop {
                        RecordingInputStatusView(controller: controller)
                    } else {
                        recordingFailureActions
                    }
                }
                Spacer()
            }
        }
        .navigationTitle("Recording")
        // While recording the stage's kicker names it; the window menu keeps the title.
        .toolbar(removing: controller.phase == .recording ? .title : nil)
        .liveTranslation(controller)
        .task { await startRecording() }
        .task { apuntadorAnswersAvailable = await services.companionAnswersAvailable() }
        .onChange(of: controller.phase, initial: true) { _, phase in
            switch phase {
            case .recording:
                if services.pendingRecordingStartInHUD {
                    services.pendingRecordingStartInHUD = false
                    enterCompactMode()
                }
            case .idle, .done, .failed:
                services.pendingRecordingStartInHUD = false
            case .preparing, .processing:
                break
            }
        }
        .onChange(of: services.pendingRecordingStartInHUD) { _, requested in
            if requested, controller.phase == .recording {
                services.pendingRecordingStartInHUD = false
                enterCompactMode()
            }
        }
        .onDisappear {
            services.pendingRecordingStartInHUD = false
            hud.close()
        }
    }

    @MainActor
    private func startRecording() async {
        guard startsAutomatically else { return }
        await controller.start(services: services, event: event)

        services.simulateStopIntentIfRequested()
    }

    /// Who is talking beside the assist panel, the strip, then the captions
    /// taking the rest. Narrower, the panel goes under the captions. Each part
    /// is one instance at either width, so a resize keeps the panel's cards,
    /// the note field's focus and where the captions were scrolled.
    private var stage: some View {
        let sideBySide = RecordingStageLayout.isSideBySide(width: stageSize.width)
        return RecordingStageArrangement(
            sideBySide: sideBySide, assistFraction: draggingFraction ?? assistFraction
        ) {
            RecordingLiveVoicesTable(
                model: controller.liveVoices, startedAt: controller.startedAt,
                fit: RecordingStageLayout.voices(height: stageSize.height, sideBySide: sideBySide))
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { voicesHeight = $0 }
                .stagePart(.voices)
                .accessibilitySortPriority(4)
            RecordingLiveStrip(model: controller.liveVoices, startedAt: controller.startedAt)
                .stagePart(.strip)
                .accessibilitySortPriority(2)
            LiveRecordingCaptionsView(controller: controller)
                .stagePart(.captions)
                .accessibilitySortPriority(1)
            if !sideBySide {
                assistDivider(total: RecordingStageLayout.assistSplitTotal(
                    stageHeight: stageSize.height, voicesHeight: voicesHeight))
                    .stagePart(.divider)
            }
            // Clipped to its frame: a short stage lowers the panel instead of overflowing it.
            assistPanel
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .stagePart(.panel)
                // Beside the voices the panel is read right after them, as it sits.
                .accessibilitySortPriority(sideBySide ? 3 : 0)
        }
        .accessibilityElement(children: .contain)
    }

    private var assistPanel: some View {
        RecordingAssistPanel(
            controller: controller,
            apuntadorState: RecordingApuntadorState.resolve(
                enabled: controller.companionEnabled,
                detectorAvailable: services.companionAvailable,
                answersAvailable: apuntadorAnswersAvailable),
            openApuntadorSettings: {
                services.pendingSettingsCategory = .intelligence
                openSettings()
            })
    }

    private func assistDivider(total: CGFloat) -> some View {
        Capsule()
            .fill(PVDesign.line2)
            .frame(width: 46, height: 4)
            .frame(maxWidth: .infinity, minHeight: RecordingAssistLayout.dividerHeight)
            .contentShape(Rectangle())
            // `set`, not `push`/`pop`: the divider only exists inside the
            // recording phase, so a teardown while the pointer rests on it
            // never delivers the matching exit and the pushed cursor would
            // outlive the view.
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let anchor = dividerAnchor ?? assistFraction
                        dividerAnchor = anchor
                        draggingFraction = RecordingAssistLayout.fraction(
                            from: anchor,
                            draggedUpBy: -value.translation.height,
                            total: total)
                    }
                    .onEnded { _ in
                        if let dragged = draggingFraction { assistFraction = dragged }
                        draggingFraction = nil
                        dividerAnchor = nil
                    })
            .accessibilityElement()
            .accessibilityLabel(L10n.text("Assist area height"))
            .accessibilityIdentifier("recording-assist-divider")
            .accessibilityAdjustableAction { direction in
                let step = RecordingAssistLayout.fractionStep
                switch direction {
                case .increment:
                    assistFraction = RecordingAssistLayout.clamp(assistFraction + step)
                case .decrement:
                    assistFraction = RecordingAssistLayout.clamp(assistFraction - step)
                @unknown default:
                    break
                }
            }
    }

    private func stop() {
        Task { await controller.stop(services: services) }
    }

    /// Shrinks the recording to the floating HUD and miniaturizes the main
    /// window (Dock keeps it reachable). The HUD auto-expands back when the
    /// recording leaves the `.recording` phase.
    private func enterCompactMode() {
        guard !hud.isVisible else { return }
        hud.show(content: RecordingHUDView(
            controller: controller,
            onExpand: { exitCompactMode() },
            onStop: stop,
            onHeight: { [hud] height in hud.setContentHeight(height) }))
        let mainWindow = NSApp.windows.first {
            !($0 is NSPanel) && $0.canBecomeMain && $0.isVisible
        }
        (mainWindow ?? NSApp.keyWindow)?.miniaturize(nil)
    }

    private func exitCompactMode() {
        hud.close()
        for window in NSApp.windows where window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

}

/// High-frequency caption projection has its own observation boundary. Mic
/// meter updates and capture-health counters can now refresh the toolbar or a
/// banner without rebuilding the bounded transcript carousel.
private struct LiveRecordingCaptionsView: View {
    @Bindable var controller: RecordingController

    var body: some View {
        let projection = LiveCaptionParagraphProjector.project(
            captions: controller.captions,
            liveSpeakerLabels: controller.liveSpeakerLabels,
            translations: controller.translations,
            volatilePreviews: Array(controller.speechVolatileByChannel.values))
        GeometryReader { geo in
            FocusedTranscriptView(
                segments: projection.segments,
                activeID: projection.activeID,
                height: geo.size.height,
                anchor: UnitPoint(x: 0.5, y: 0.82),
                followSignal: projection.activeEndTime,
                mode: .live,
                scrollAccessibilityIdentifier: "recording-live-transcript"
            ) { segment, active in
                captionRow(
                    segment,
                    active: active,
                    translation: projection.translations[segment.id])
            }
        }
        // Lines leave under the hairline by fading out, never cut in half.
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: 6)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
                Color.black
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(PVDesign.line).frame(height: 1)
        }
    }

    /// Who and when in a right-aligned margin, then the words; the newest
    /// line is the large one and older words dim above it.
    private func captionRow(
        _ segment: TranscriptSegment,
        active: Bool,
        translation: String?
    ) -> some View {
        let key = LiveVoiceStage.key(for: segment, labels: controller.liveSpeakerLabels)
        return HStack(alignment: .firstTextBaseline, spacing: 18) {
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 5) {
                    // Live voices are unnamed, so grey; reading the cast would rebuild captions every refresh.
                    VoiceDot(tint: key == LiveVoiceStage.youKey ? .you : .grey, size: 7)
                    Text(LiveVoiceName.of(key: key))
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(nameInk(key))
                        .lineLimit(1)
                }
                Text(ClockFormat.mmss(segment.startTime))
                    .font(PVFont.timeCode(.caption2))
                    .foregroundStyle(.ink3)
            }
            .frame(width: Self.marginWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(segment.text)
                    .font(.system(size: active ? 21 : 16.5, weight: active ? .medium : .regular))
                    .lineSpacing(active ? 5 : 4)
                    .foregroundStyle(segment.isFinal ? PVDesign.ink : PVDesign.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(
                        (segment.liveUpdateMode == .rangeRevision || segment.liveUpdateMode == .tokenPreview)
                        ? "recording-live-preview-\(segment.channel.rawValue)"
                        : "recording-live-caption-\(segment.id.uuidString)")
                if let translated = translation {
                    translatedCaption(translated, segmentID: segment.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liveCaptionFade()
        }
        .padding(.vertical, 3)
    }

    private static let marginWidth: CGFloat = 76

    private func translatedCaption(
        _ translated: String,
        segmentID: UUID
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // The language is named once, in the Translate picker; each
            // line carries only the mark and keeps the full name for
            // assistive technology.
            Label(liveTranslationLabel, systemImage: PVSymbol.translate)
                .labelStyle(.iconOnly)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PVDesign.green)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(liveTranslationLabel)
                .accessibilityIdentifier(
                    "recording-live-translation-\(segmentID.uuidString)")
            Text(translated)
                .font(.callout)
                .foregroundStyle(PVDesign.ink)
        }
        .pvCard(.generated, padding: 8)
    }

    private var liveTranslationLabel: String {
        switch LanguageCode(controller.translationTarget)?.identifier {
        case "es":
            L10n.text("Spanish translation")
        case "en":
            L10n.text("English translation")
        default:
            L10n.text("Translation")
        }
    }

    /// Voice hues are fills, not text colours: names stay ink beside the dot.
    private func nameInk(_ key: String) -> Color {
        switch key {
        case LiveVoiceStage.youKey: PVDesign.youInk
        case LiveVoiceStage.unlabelledKey: PVDesign.ink3
        default: PVDesign.ink2
        }
    }
}

// MARK: - Status notices
//
// Everything the recording wants to say, ranked. The strip shows the first
// and folds the rest; each notice keeps the identifier it always had.
extension RecordingView {
    var notices: [RecordingNotice] {
        var list: [RecordingNotice] = []
        if let diskNotice = diskSpaceNotice { list.append(diskNotice) }
        if let micHealth = microphoneCaptureHealthNotice { list.append(micHealth) }
        if let callEnded = callEndedNotice { list.append(callEnded) }
        if let health = systemCaptureHealthNotice { list.append(health) }
        if let message = Self.proFeaturesTurnedOffMessage(controller.proFeaturesTurnedOffAtStart) {
            list.append(RecordingNotice(
                id: "recording-pro-turned-off",
                severity: .info,
                message: message,
                symbol: "star.circle",
                actions: [dismissAction("recording-pro-turned-off-dismiss") {
                    controller.dismissProFeaturesTurnedOffNotice()
                }]))
        }
        if controller.liveTranscriptState == .failed {
            list.append(RecordingNotice(
                id: "recording-transcript-deferred",
                severity: .error,
                message: L10n.text(
                    "Live captions could not start. Audio is safe; Stop will create the complete transcript.")))
        }
        if controller.systemAudioMissing && !systemWarningDismissed {
            var actions: [RecordingNotice.Action] = []
            if !controller.tappedMeetingApps.isEmpty, controller.suggestsGlobalCapture {
                actions.append(RecordingNotice.Action(
                    title: L10n.text("Capture all system audio"),
                    identifier: "recording-switch-global-capture",
                    prominent: true) {
                    controller.switchSystemCaptureToGlobal()
                })
            }
            actions.append(dismissAction("recording-system-audio-missing-dismiss") {
                systemWarningDismissed = true
            })
            list.append(RecordingNotice(
                id: "recording-system-audio-missing",
                severity: .warning,
                message: L10n.text("Can't hear the others. Check your output device."),
                symbol: "speaker.slash.fill",
                actions: actions))
        }
        if controller.systemAudioClipping && !clippingWarningDismissed {
            list.append(RecordingNotice(
                id: "recording-system-audio-clipping",
                severity: .warning,
                message: L10n.text(
                    "The other participants' audio is clipping — transcript accuracy may be lower."),
                symbol: "waveform.badge.exclamationmark",
                actions: [dismissAction("recording-system-audio-clipping-dismiss") {
                    clippingWarningDismissed = true
                }]))
        }
        if controller.micLevelLow {
            list.append(RecordingNotice(
                id: "recording-mic-low",
                severity: .warning,
                message: L10n.text(
                    "Your voice sounds low — move closer or use headphones with a microphone")))
        }
        if controller.liveTranscriptState == .preparing {
            list.append(RecordingNotice(
                id: "recording-transcript-deferred",
                severity: .info,
                message: L10n.text("Recording. Captions start when the model is ready."),
                symbol: "waveform.badge.clock"))
        }
        list.append(contentsOf: translationNotices)
        if !controller.tappedMeetingApps.isEmpty && controller.tappedMeetingApps != acknowledgedTappedApps {
            list.append(RecordingNotice(
                id: "recording-app-tap",
                severity: .info,
                message: L10n.format(
                    "Capturing %@ directly; unrelated app audio stays out.",
                    controller.tappedMeetingApps.joined(separator: ", ")),
                symbol: "airpods",
                actions: [RecordingNotice.Action(
                    title: L10n.text("Got it"),
                    identifier: "recording-app-tap-dismiss",
                    prominent: false) { acknowledgedTappedApps = controller.tappedMeetingApps }]))
        }
        return list
    }

    static func proFeaturesTurnedOffMessage(_ features: [ProFeature]) -> String? {
        switch (features.contains(.liveApuntador), features.contains(.liveTranslation)) {
        case (true, true):
            L10n.text("Apuntador and live translation were turned off: they need Portavoz Pro.")
        case (true, false):
            L10n.text("Apuntador was turned off: it needs Portavoz Pro.")
        case (false, true):
            L10n.text("Live translation was turned off: it needs Portavoz Pro.")
        case (false, false):
            nil
        }
    }

    /// Both sides went quiet after the call was heard. Speech dismisses it on
    /// its own; otherwise the recording stops when the countdown ends.
    private var callEndedNotice: RecordingNotice? {
        guard case .asking(let secondsUntilStop) = controller.callEnd else { return nil }
        return RecordingNotice(
            id: "recording-call-ended",
            severity: .warning,
            message: L10n.format(
                "Did the call end? Both sides are quiet. Recording stops in %@.",
                Duration.seconds(secondsUntilStop).formatted(.time(pattern: .minuteSecond))),
            actions: [
                RecordingNotice.Action(
                    title: L10n.text("Keep recording"),
                    identifier: "recording-call-ended-keep",
                    prominent: false) { controller.keepRecordingAfterCallEnded() },
                RecordingNotice.Action(
                    title: L10n.text("Stop now"),
                    identifier: "recording-call-ended-stop",
                    prominent: true) { Task { await controller.stop(services: services) } }
            ])
    }

    private var diskSpaceNotice: RecordingNotice? {
        if controller.diskFullDetected
            || controller.microphoneCaptureHealth == .diskFull
            || controller.systemCaptureHealth == .diskFull {
            return RecordingNotice(
                id: "recording-disk-full",
                severity: .error,
                message: L10n.text(
                    "There is no space left on the disk. Free up space or stop now to keep what was recorded."),
                symbol: "externaldrive.badge.exclamationmark",
                actions: [
                    RecordingNotice.Action(
                        title: L10n.text("Open Storage"),
                        identifier: "recording-disk-full-open-storage",
                        prominent: true) {
                        services.pendingSettingsCategory = .data
                        openSettings()
                    },
                    RecordingNotice.Action(
                        title: L10n.text("Show folder"),
                        identifier: "recording-disk-full-show-folder",
                        prominent: false) {
                        NSWorkspace.shared.open(services.audioRoot)
                    }
                ])
        }
        if controller.lowDiskSpaceMinutes != nil {
            return RecordingNotice(
                id: "recording-low-disk-space",
                severity: .warning,
                message: L10n.text("Disk space is running low for recording."),
                symbol: "externaldrive.badge.exclamationmark",
                actions: [
                    RecordingNotice.Action(
                        title: L10n.text("Open Storage"),
                        identifier: "recording-low-disk-open-storage",
                        prominent: false) {
                        services.pendingSettingsCategory = .data
                        openSettings()
                    }
                ])
        }
        return nil
    }

    private var microphoneCaptureHealthNotice: RecordingNotice? {
        switch controller.microphoneCaptureHealth {
        case .healthy, .diskFull:
            return nil
        case .stalled, .recovering:
            return RecordingNotice(
                id: "recording-microphone-capture-health",
                severity: .warning,
                message: L10n.text("Microphone stopped — reconnecting…"),
                symbol: "mic.slash.fill")
        case .recovered:
            return RecordingNotice(
                id: "recording-microphone-capture-health",
                severity: .success,
                message: L10n.text("Microphone capture recovered."),
                symbol: "mic.fill")
        case .failed:
            return RecordingNotice(
                id: "recording-microphone-capture-failure",
                severity: .error,
                message: L10n.text("Microphone capture failed. Stop and start a new recording."),
                symbol: "mic.slash.fill")
        }
    }

    /// A tap that stops invoking its callback is different from silent audio:
    /// the remote timeline has stopped advancing. This notice cannot be
    /// dismissed; it clears only after frames return or the recording ends.
    private var systemCaptureHealthNotice: RecordingNotice? {
        let id = "recording-system-capture-health"
        switch controller.systemCaptureHealth {
        case .healthy, .diskFull:
            return nil
        case .stalled, .recovering:
            if controller.shouldSuggestStopForRemoteOutage {
                return RecordingNotice(
                    id: id,
                    severity: .warning,
                    message: L10n.text(
                        "Remote audio has been unavailable for two minutes. If the call ended, stop this recording."),
                    actions: [RecordingNotice.Action(
                        title: L10n.text("Stop now"),
                        identifier: "recording-stop-after-remote-outage",
                        prominent: true) { Task { await controller.stop(services: services) } }])
            }
            return RecordingNotice(
                id: id,
                severity: .warning,
                message: L10n.text(
                    "Remote audio stopped — reconnecting… Your microphone is still recording."))
        case .recovered:
            return RecordingNotice(
                id: id, severity: .success, message: L10n.text("Remote audio capture recovered."))
        case .failed:
            return RecordingNotice(
                id: id,
                severity: .error,
                message: L10n.text(
                    "Remote audio capture failed. Stop and start a new recording to avoid losing the call."))
        }
    }

    /// Live translation needs a language pack Apple hasn't downloaded yet. The
    /// system sheet never pops up on its own mid-meeting — the notice makes
    /// the download a deliberate choice, and the fetch runs in the background.
    private var translationNotices: [RecordingNotice] {
        if controller.translationNeedsDownload {
            return [RecordingNotice(
                id: "recording-translation-download",
                severity: .info,
                message: L10n.text("Live translation needs a one-time language download."),
                symbol: "arrow.down.circle",
                actions: [
                    RecordingNotice.Action(
                        title: L10n.text("Download"),
                        identifier: "recording-translation-download-approve",
                        prominent: true) { controller.translationDownloadApproved = true },
                    RecordingNotice.Action(
                        title: L10n.text("Not now"),
                        identifier: "recording-translation-download-decline",
                        prominent: false) { controller.translationTarget = nil }
                ])]
        }
        guard controller.translationState.shouldPresentStatus(
            liveTranscriptState: controller.liveTranscriptState),
            let key = controller.translationState.statusMessageKey
        else { return [] }
        return [RecordingNotice(
            id: "recording-live-translation-status",
            severity: controller.translationState == .failed ? .error : .info,
            message: L10n.text(key),
            symbol: controller.translationState == .failed ? nil : "character.bubble")]
    }

    private func dismissAction(
        _ identifier: String,
        perform: @escaping @MainActor () -> Void
    ) -> RecordingNotice.Action {
        RecordingNotice.Action(
            title: L10n.text("Dismiss"), identifier: identifier, prominent: false, perform: perform)
    }
}

private extension RecordingView {
    @ViewBuilder
    private var recordingFailureActions: some View {
        if let context = controller.failureContext {
            switch context.recovery {
            case .retry:
                Button {
                    Task { await controller.start(services: services, event: event) }
                } label: {
                    Label("Try again", systemImage: PVSymbol.retry)
                }
                .buttonStyle(.pvPrimary)
                .accessibilityIdentifier("recording-retry")
            case .library:
                Button {
                    route = nil
                } label: {
                    Label("Open Library", systemImage: "books.vertical")
                }
                .buttonStyle(.pvPrimary)
                    .accessibilityIdentifier("recording-open-library")
            case .supportDiagnostics:
                Button {
                    services.pendingSettingsCategory = .data
                    openSettings()
                } label: {
                    Label("Open support diagnostics", systemImage: "stethoscope")
                }
                .buttonStyle(.pvPrimary)
                .accessibilityIdentifier("recording-open-support-diagnostics")
            }
        }
        Button {
            route = nil
        } label: {
            Label("Back", systemImage: "chevron.left")
        }
        .accessibilityIdentifier("recording-back")
    }

    private var preparingText: String {
        if case .downloading(let status) = services.modelsState {
            return status
        }
        return L10n.text("Preparing…")
    }

}
