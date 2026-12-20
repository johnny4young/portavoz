import Foundation

/// Content-free capture authority, independent of processing and media health.
public enum CaptureFailure: String, Codable, Sendable {
    case overloaded
    case invalidFormat
    case sourceFailed
    case writerFailed
    case diskFull
    case cancelled
}

/// Open-vocabulary reason for a recorded capture discontinuity. Unknown raw
/// strings from newer app versions decode to `.unknown` instead of throwing.
public enum CaptureDiscontinuityReason: String, Codable, Equatable, Sendable {
    case initialOffset
    case routeChange
    case processJoined
    case globalSwitch
    case recovery
    case clockJump
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CaptureDiscontinuityReason(rawValue: raw) ?? .unknown
    }
}

/// Exact integer-frame silence interval padded into a channel's CAF stream.
public struct CaptureDiscontinuity: Codable, Equatable, Sendable {
    /// Shared discontinuity threshold: mid-stream gaps above this duration flag
    /// `requiresAttention`, and gaps of at least this duration split decode
    /// windows and transcript segments.
    public static let significantGapSeconds: TimeInterval = 0.5

    public let startFrame: Int64
    public let frameCount: Int64
    public let reason: CaptureDiscontinuityReason

    public init(startFrame: Int64, frameCount: Int64, reason: CaptureDiscontinuityReason) {
        self.startFrame = startFrame
        self.frameCount = frameCount
        self.reason = reason
    }

    public var endFrame: Int64 { startFrame + frameCount }
}

public struct CaptureChannelReport: Codable, Equatable, Sendable {
    /// Total mid-stream silence above this duration flags `requiresAttention`
    /// even when every individual discontinuity stays below `significantGapSeconds`.
    public static let cumulativeMidStreamAttentionSeconds: TimeInterval = 2.0
    /// Mid-stream gaps up to this length are clock jitter and never count toward
    /// the cumulative total, so long recordings do not accumulate false alerts.
    public static let cumulativeJitterFloorSeconds: TimeInterval = 0.1

    public let channel: AudioChannel
    /// Counts include timeline padding. Nil means the producer cannot prove it.
    public let acceptedFrames: Int64?
    /// Mid-stream missing-audio silence frames only (excludes startup alignment).
    public let paddingFrames: Int64?
    /// Frames rejected at admission, not an estimate of later unrecorded time.
    public let rejectedFrames: Int64?
    /// Successful native appends only; nil after an ambiguous native write error.
    public let writtenFrames: Int64?
    public let failure: CaptureFailure?
    public let publicationFailed: Bool
    /// Content-free PIDs added dynamically to a per-process tap mid-session.
    public let addedProcessIDs: [Int32]?
    /// Exact pinned stream sample rate used to project frame bounds to seconds.
    public let sampleRate: Double?
    /// Startup `.initialOffset` alignment silence frames included in `acceptedFrames`.
    public let alignmentPaddingFrames: Int64?
    /// Ordered, non-overlapping integer-frame discontinuities padded into the file.
    public let discontinuities: [CaptureDiscontinuity]?
    /// True when the discontinuity cap was reached or invalid diagnostics were dropped.
    public let discontinuitiesTruncated: Bool?

    public init(
        channel: AudioChannel, acceptedFrames: Int64? = nil,
        paddingFrames: Int64? = nil, rejectedFrames: Int64? = nil,
        writtenFrames: Int64? = nil, failure: CaptureFailure? = nil,
        publicationFailed: Bool = false,
        addedProcessIDs: [Int32]? = nil,
        sampleRate: Double? = nil,
        alignmentPaddingFrames: Int64? = nil,
        discontinuities: [CaptureDiscontinuity]? = nil,
        discontinuitiesTruncated: Bool? = nil
    ) {
        self.channel = channel
        self.acceptedFrames = acceptedFrames
        self.paddingFrames = paddingFrames
        self.rejectedFrames = rejectedFrames
        self.writtenFrames = writtenFrames
        self.failure = failure
        self.publicationFailed = publicationFailed
        self.addedProcessIDs = addedProcessIDs
        self.sampleRate = sampleRate
        self.alignmentPaddingFrames = alignmentPaddingFrames
        self.discontinuities = discontinuities?.isEmpty == true ? nil : discontinuities
        self.discontinuitiesTruncated = discontinuitiesTruncated
    }

    /// Tolerant decoding for newer optional diagnostic fields: an unknown
    /// reason or broken diagnostic invariant strips the map rather than making
    /// the stored or synced meeting unreadable.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A map reshaped by a newer peer is dropped and marked truncated.
        var discontinuities: [CaptureDiscontinuity]?
        var mapUndecodable = false
        do {
            discontinuities = try container.decodeIfPresent(
                [CaptureDiscontinuity].self, forKey: .discontinuities)
        } catch {
            mapUndecodable = true
        }
        let decoded = CaptureChannelReport(
            channel: try container.decode(AudioChannel.self, forKey: .channel),
            acceptedFrames: try container.decodeIfPresent(Int64.self, forKey: .acceptedFrames),
            paddingFrames: try container.decodeIfPresent(Int64.self, forKey: .paddingFrames),
            rejectedFrames: try container.decodeIfPresent(Int64.self, forKey: .rejectedFrames),
            writtenFrames: try container.decodeIfPresent(Int64.self, forKey: .writtenFrames),
            failure: try container.decodeIfPresent(CaptureFailure.self, forKey: .failure),
            publicationFailed: try container.decodeIfPresent(Bool.self, forKey: .publicationFailed) ?? false,
            addedProcessIDs: try container.decodeIfPresent([Int32].self, forKey: .addedProcessIDs),
            sampleRate: try container.decodeIfPresent(Double.self, forKey: .sampleRate),
            alignmentPaddingFrames: try container.decodeIfPresent(Int64.self, forKey: .alignmentPaddingFrames),
            discontinuities: discontinuities,
            discontinuitiesTruncated: mapUndecodable ? true : try container.decodeIfPresent(
                Bool.self, forKey: .discontinuitiesTruncated))
        self = decoded.hasValidDiagnostics ? decoded : decoded.sanitizingInvalidDiagnostics()
    }

    var syncComparable: CaptureChannelReport {
        CaptureChannelReport(
            channel: channel, acceptedFrames: acceptedFrames, paddingFrames: paddingFrames,
            rejectedFrames: rejectedFrames, writtenFrames: writtenFrames, failure: failure,
            publicationFailed: publicationFailed)
    }

    public var requiresAttention: Bool {
        failure != nil || publicationFailed || hasSignificantMidStreamPadding
            || (rejectedFrames ?? 0) > 0
            || (acceptedFrames != nil && writtenFrames != acceptedFrames)
    }

    private var hasSignificantMidStreamPadding: Bool {
        guard let paddingFrames, paddingFrames > 0 else { return false }
        guard let sampleRate, sampleRate.isFinite, sampleRate > 0 else { return true }
        let singleThreshold = sampleRate * CaptureDiscontinuity.significantGapSeconds
        guard let discontinuities, discontinuitiesTruncated != true else {
            return Double(paddingFrames) > singleThreshold
        }
        let jitterFloor = sampleRate * Self.cumulativeJitterFloorSeconds
        var cumulative = 0.0
        for gap in discontinuities where gap.reason != .initialOffset {
            let frames = Double(gap.frameCount)
            if frames > singleThreshold { return true }
            if frames > jitterFloor { cumulative += frames }
        }
        return cumulative > sampleRate * Self.cumulativeMidStreamAttentionSeconds
    }

    public var hasValidCounts: Bool {
        let counts = [acceptedFrames, paddingFrames, rejectedFrames, writtenFrames].compactMap { $0 }
        guard counts.allSatisfy({ $0 >= 0 }) else { return false }
        if let acceptedFrames {
            if let paddingFrames, paddingFrames > acceptedFrames { return false }
            if let writtenFrames, writtenFrames > acceptedFrames { return false }
        }
        return true
    }

    public var hasValidDiagnostics: Bool {
        if let sampleRate, !(sampleRate.isFinite && sampleRate > 0) { return false }
        if let alignmentPaddingFrames {
            guard alignmentPaddingFrames >= 0 else { return false }
            if let acceptedFrames {
                let (sum, overflow) = (paddingFrames ?? 0).addingReportingOverflow(alignmentPaddingFrames)
                if overflow || sum > acceptedFrames { return false }
            }
        }
        guard let discontinuities else { return true }
        return Self.validateDiscontinuities(
            discontinuities,
            acceptedFrames: acceptedFrames,
            paddingFrames: paddingFrames,
            alignmentPaddingFrames: alignmentPaddingFrames,
            truncated: discontinuitiesTruncated == true)
    }

    /// Strips invalid diagnostic metadata while preserving core conservation counts.
    public func sanitizingInvalidDiagnostics() -> CaptureChannelReport {
        let validRate = sampleRate.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let validAlignment: Int64? = alignmentPaddingFrames.flatMap { value in
            guard value >= 0 else { return nil }
            if let acceptedFrames {
                let (sum, overflow) = (paddingFrames ?? 0).addingReportingOverflow(value)
                guard !overflow, sum <= acceptedFrames else { return nil }
            }
            return value
        }
        let hadDiscontinuities = discontinuities != nil || discontinuitiesTruncated == true
        return CaptureChannelReport(
            channel: channel, acceptedFrames: acceptedFrames, paddingFrames: paddingFrames,
            rejectedFrames: rejectedFrames, writtenFrames: writtenFrames, failure: failure,
            publicationFailed: publicationFailed, addedProcessIDs: addedProcessIDs,
            sampleRate: validRate, alignmentPaddingFrames: validAlignment,
            discontinuities: nil,
            discontinuitiesTruncated: hadDiscontinuities ? true : nil)
    }

    public func discontinuityIntervals() -> [Range<TimeInterval>] {
        guard let sampleRate, sampleRate.isFinite, sampleRate > 0, let discontinuities else {
            return []
        }
        return discontinuities.compactMap { entry in
            guard entry.startFrame >= 0, entry.frameCount > 0 else { return nil }
            let start = Double(entry.startFrame) / sampleRate
            let end = Double(entry.startFrame + entry.frameCount) / sampleRate
            guard start.isFinite, end.isFinite, end > start else { return nil }
            return start..<end
        }
    }

    private static func validateDiscontinuities(
        _ discontinuities: [CaptureDiscontinuity],
        acceptedFrames: Int64?,
        paddingFrames: Int64?,
        alignmentPaddingFrames: Int64?,
        truncated: Bool
    ) -> Bool {
        var previousEnd: Int64 = 0
        var initialSum: Int64 = 0
        var midStreamSum: Int64 = 0
        for entry in discontinuities {
            guard entry.startFrame >= previousEnd, entry.frameCount > 0,
                  entry.reason != .unknown else { return false }
            let (end, endOverflow) = entry.startFrame.addingReportingOverflow(entry.frameCount)
            guard !endOverflow else { return false }
            if let acceptedFrames, end > acceptedFrames { return false }
            if entry.reason == .initialOffset {
                let (next, overflow) = initialSum.addingReportingOverflow(entry.frameCount)
                guard !overflow else { return false }
                initialSum = next
            } else {
                let (next, overflow) = midStreamSum.addingReportingOverflow(entry.frameCount)
                guard !overflow else { return false }
                midStreamSum = next
            }
            previousEnd = end
        }
        guard !truncated else { return true }
        return initialSum == (alignmentPaddingFrames ?? 0) && midStreamSum == (paddingFrames ?? 0)
    }

    private enum CodingKeys: String, CodingKey {
        case channel, acceptedFrames, paddingFrames, rejectedFrames, writtenFrames
        case failure, publicationFailed, addedProcessIDs, sampleRate
        case alignmentPaddingFrames, discontinuities, discontinuitiesTruncated
    }
}

public struct CaptureReport: Codable, Equatable, Sendable {
    public let channels: [CaptureChannelReport]

    public init(channels: [CaptureChannelReport]) throws {
        guard !channels.isEmpty,
              Set(channels.map(\.channel)).count == channels.count,
              channels.allSatisfy(\.hasValidCounts)
        else { throw InvalidReport.invalidChannels }
        self.channels = channels.sorted { $0.channel.rawValue < $1.channel.rawValue }
    }

    public static func unverified(channels: Set<AudioChannel>) -> CaptureReport? {
        guard !channels.isEmpty else { return nil }
        return CaptureReport(validatedChannels: channels.sorted { $0.rawValue < $1.rawValue }.map {
            CaptureChannelReport(channel: $0, failure: .sourceFailed)
        })
    }

    private init(validatedChannels: [CaptureChannelReport]) { channels = validatedChannels }

    public var requiresAttention: Bool { channels.contains(where: \.requiresAttention) }

    public func discontinuityIntervals(for channel: AudioChannel) -> [Range<TimeInterval>] {
        channels.first { $0.channel == channel }?.discontinuityIntervals() ?? []
    }

    /// Equality without optional peer-tolerant diagnostic metadata that an older
    /// peer drops when sending the same report back.
    public func hasSameEvidence(as other: CaptureReport) -> Bool {
        channels.map(\.syncComparable) == other.channels.map(\.syncComparable)
    }

    private enum CodingKeys: String, CodingKey { case channels }
    private enum InvalidReport: Error { case invalidChannels }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(channels: values.decode([CaptureChannelReport].self, forKey: .channels))
    }
}
