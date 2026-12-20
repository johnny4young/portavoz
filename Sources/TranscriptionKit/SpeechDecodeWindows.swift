import Foundation
import PortavozCore

/// Finds where people speak in 16 kHz mono samples.
public protocol SpeechRegionDetecting: Sendable {
    func speechRegions(in samples: [Float]) async throws -> [ClosedRange<TimeInterval>]
}

/// Packs detected speech into the windows Whisper decodes, so silence never
/// reaches the decoder and every window keeps its real timestamps.
public enum SpeechDecodeWindows {
    /// Whisper sees 30 s at a time; packing stops short of that.
    static let maximumWindow: TimeInterval = 28
    /// Pauses up to this long stay inside one window and keep sentence context.
    static let maximumGap: TimeInterval = 2
    static let padding: TimeInterval = 0.2

    public static func plan(
        _ regions: [ClosedRange<TimeInterval>],
        duration: TimeInterval,
        discontinuities: [Range<TimeInterval>] = []
    ) -> [Range<TimeInterval>] {
        let gaps = TranscriptDiscontinuitySplitter.significantGaps(in: discontinuities)
        let padded = regions
            .flatMap { paddedSlices(for: $0, duration: duration, gaps: gaps) }
            .sorted { $0.lowerBound < $1.lowerBound }
        var windows: [Range<TimeInterval>] = []
        for region in padded {
            guard let last = windows.last else {
                windows.append(region)
                continue
            }
            let joined = last.lowerBound..<max(last.upperBound, region.upperBound)
            let crossesGap = gaps.contains {
                $0.upperBound > last.lowerBound && $0.lowerBound < region.upperBound
            }
            if !crossesGap,
               region.lowerBound <= last.upperBound
                || (region.lowerBound - last.upperBound <= maximumGap
                    && joined.upperBound - joined.lowerBound <= maximumWindow) {
                windows[windows.count - 1] = joined
            } else {
                windows.append(region)
            }
        }
        return windows
    }

    private static func paddedSlices(
        for region: ClosedRange<TimeInterval>,
        duration: TimeInterval,
        gaps: [Range<TimeInterval>]
    ) -> [Range<TimeInterval>] {
        guard !gaps.isEmpty else {
            let slice = max(0, region.lowerBound - padding)..<min(duration, region.upperBound + padding)
            return slice.isEmpty ? [] : [slice]
        }
        let regionStart = max(0, region.lowerBound)
        let regionEnd = min(duration, region.upperBound)
        guard regionEnd > regionStart else { return [] }
        let slices = TranscriptDiscontinuitySplitter.survivingIntervals(
            for: regionStart..<regionEnd, subtracting: gaps)
        return slices.compactMap { slice in
            // Slice ends may sit within the splitter's epsilon of a gap edge.
            let floorBound = gaps.last { $0.lowerBound < slice.lowerBound }?.upperBound ?? 0
            let ceilBound = gaps.first { $0.upperBound > slice.upperBound }?.lowerBound ?? duration
            let start = max(floorBound, max(0, slice.lowerBound - padding))
            let end = min(ceilBound, min(duration, slice.upperBound + padding))
            return end > start ? start..<end : nil
        }
    }

    /// Romance languages Whisper confuses with Spanish on far or quiet speech.
    static let closeToSpanish: Set<String> = ["pt", "gl", "ca", "it", "oc"]

    /// Each window's decoding language. Automatic detection is limited to the
    /// languages Portavoz supports; a window detected outside them (silence
    /// labelled Japanese, English labelled German) takes the channel majority,
    /// or the closest supported language when no window has one.
    public static func languages(
        detected: [String?],
        allowed: Set<String>
    ) -> [String?] {
        var counts: [String: Int] = [:]
        for language in detected.compactMap({ $0 }) where allowed.contains(language) {
            counts[language, default: 0] += 1
        }
        let majority = counts.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.key
        return detected.map { language in
            guard let language else { return majority }
            if allowed.contains(language) { return language }
            return majority ?? closestSupported(to: language, allowed: allowed)
        }
    }

    static func closestSupported(to language: String, allowed: Set<String>) -> String? {
        if closeToSpanish.contains(language), allowed.contains("es") { return "es" }
        return allowed.contains("en") ? "en" : allowed.min()
    }
}
