import ApplicationKit
import Foundation
import Observation
import PortavozCore
import TranscriptionKit

/// What the stage footer states about the capture: the input, call-safe
/// capture and the language. Its own observation boundary, so captions
/// streaming in never re-render the footer unless one of these changes.
@MainActor
@Observable
final class RecordingCaptureFactsModel {
    private(set) var inputName: String?
    private(set) var isCallSafe = false
    private(set) var language = TranscriptLanguagePolicy.automatic
    /// The one language auto-detect hears in recent rows, if it hears only one.
    private(set) var spokenLanguage: String?

    @ObservationIgnored private var sampledRows = 0
    /// A late report from an ended capture never renames the next one.
    @ObservationIgnored private var generation = 0

    static let eagerRows = 6
    static let window = 24

    var languageLabel: String {
        RecordingCaptureFact.language(policy: language, spoken: spokenLanguage)
    }

    /// From what the capture opened; the session then names the device it actually has open.
    func apply(
        microphone: StartRecordingMicrophone?,
        language: TranscriptLanguagePolicy,
        session: (any StartRecordingSession)?
    ) {
        stopFollowing()
        inputName = microphone?.name
        isCallSafe = microphone?.isCallSafe ?? false
        self.language = language
        spokenLanguage = nil
        sampledRows = 0
        let current = generation
        // The main queue keeps reports in order, so a rapid switch never ends on the older name.
        session?.setMicrophoneNameHandler { [weak self] name in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current, self.inputName != name else { return }
                    self.inputName = name
                }
            }
        }
    }

    func stopFollowing() {
        generation &+= 1
    }

    /// Detects the language once per new row, every third after the sixth,
    /// never per token, and publishes only a change.
    func sample(_ captions: [TranscriptSegment]) {
        guard language == .automatic else { return }
        let rows = captions.count
        let due = rows < sampledRows
            || (rows > sampledRows && (rows <= Self.eagerRows || rows - sampledRows >= 3))
        guard due else { return }
        sampledRows = rows
        let detected = SpokenLanguageDetector.homogeneousLanguage(
            in: captions.suffix(Self.window).filter(\.isFinal))
        if detected != spokenLanguage { spokenLanguage = detected }
    }
}
