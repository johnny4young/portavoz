import Foundation

/// Device-local policy controlling automatic background AAC compression of
/// settled lossless meeting audio. Unknown stored values decode to `.manual`.
public enum AudioAutoCompressionSetting: String, CaseIterable, Codable, Equatable, Sendable {
    case manual = "manual"
    case after7Days = "7"
    case after30Days = "30"

    public static let defaultSetting: Self = .manual
    public static let defaultsKey = "portavoz.audioAutoCompression"

    public static func decode(rawValue: String?) -> Self {
        guard let rawValue, let value = Self(rawValue: rawValue) else {
            return defaultSetting
        }
        return value
    }

    public var minimumAgeDays: Int? {
        switch self {
        case .manual:
            nil
        case .after7Days:
            7
        case .after30Days:
            30
        }
    }

    public var minimumAgeSeconds: TimeInterval? {
        minimumAgeDays.map { TimeInterval($0) * 86_400 }
    }
}

/// Device-local global policy controlling automatic removal of expired meeting
/// audio files while preserving transcripts, summaries, notes, and search.
/// Unknown stored values decode to `.keep`.
public enum AudioRetentionSetting: String, CaseIterable, Codable, Equatable, Sendable {
    case keep = "keep"
    case after30Days = "30"
    case after90Days = "90"
    case after180Days = "180"
    case after365Days = "365"

    public static let defaultSetting: Self = .keep
    public static let defaultsKey = "portavoz.audioRetention"

    public static func decode(rawValue: String?) -> Self {
        guard let rawValue, let value = Self(rawValue: rawValue) else {
            return defaultSetting
        }
        return value
    }

    public var retentionDays: Int? {
        switch self {
        case .keep:
            nil
        case .after30Days:
            30
        case .after90Days:
            90
        case .after180Days:
            180
        case .after365Days:
            365
        }
    }

    public var retentionSeconds: TimeInterval? {
        retentionDays.map { TimeInterval($0) * 86_400 }
    }

    /// True only when enabling automatic deletion or shortening the retention
    /// window; lengthening or switching back to `.keep` needs no confirmation.
    public func requiresConfirmation(changingFrom previous: Self) -> Bool {
        guard let nextDays = retentionDays else { return false }
        guard let previousDays = previous.retentionDays else { return true }
        return nextDays < previousDays
    }
}
