import Foundation

/// This is a live-lane choice, not a replacement for the durable batch model.
/// Meetings default to Parakeet v3.
enum LiveSpeechSelection: String, CaseIterable {
    case parakeet
    case appleSpeech

    static let meetingKey = "meetingLiveSpeechEngine"

    /// A value no meeting lane reads, such as 1.x's dictation-only Ultra, falls back to v3.
    /// Apple Speech chosen on a Tahoe Mac (or synced from one) also falls back below macOS 26.
    static func meeting(
        defaults: UserDefaults = .standard,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Self {
        let stored = Self(rawValue: defaults.string(forKey: meetingKey) ?? "") ?? .parakeet
        if stored == .appleSpeech, !isAppleSpeechAvailable(arguments: arguments) { return .parakeet }
        return stored
    }

    static func isAppleSpeechAvailable(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        #if canImport(Speech)
        return MacOSTahoe.isRunning(arguments: arguments)
        #else
        return false
        #endif
    }
}
