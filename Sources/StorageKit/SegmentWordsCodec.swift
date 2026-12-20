import Foundation
import PortavozCore

/// Compact, text-free binary codec for `TimedWord` arrays anchored to a
/// `TranscriptSegment`'s trimmed text and millisecond bounds.
///
/// Layout (all multi-byte integers little-endian):
/// - Header (21 bytes):
///   `version: UInt8 (0x01)`
///   `segmentStartMs: Int64`
///   `segmentEndMs: Int64`
///   `wordCount: UInt32`
/// - Entry (11 bytes per word):
///   `utf8Length: UInt16`
///   `startDeltaMs: Int32` (relative to `segmentStartMs`)
///   `endDeltaMs: Int32` (relative to `segmentStartMs`)
///   `flags: UInt8` (`bit 0 = hasLeadingSpace`; upper bits reserved and must be 0)
public enum SegmentWordsCodec {
    private static let formatVersion: UInt8 = 0x01
    private static let headerBytes = 21
    private static let entryBytes = 11
    private static let leadingSpaceFlag: UInt8 = 0x01
    private static let maxSafeTimestampMs: Double = 4_503_599_627_370_496

    public static func encode(
        _ words: [TimedWord],
        for segment: TranscriptSegment
    ) -> Data? {
        guard !words.isEmpty,
              words.count <= Int(UInt32.max),
              segment.rawText == nil,
              !words.contains(where: \.isInterpolated),
              let segmentStartMs = milliseconds(from: segment.startTime),
              let segmentEndMs = milliseconds(from: segment.endTime)
        else { return nil }

        let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !words.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              TimedWord.joinedText(words).utf8.elementsEqual(trimmed.utf8)
        else { return nil }

        let (payloadBytes, payloadOverflow) = words.count.multipliedReportingOverflow(by: entryBytes)
        let (totalBytes, totalOverflow) = payloadBytes.addingReportingOverflow(headerBytes)
        guard !payloadOverflow, !totalOverflow else { return nil }

        var data = Data()
        data.reserveCapacity(totalBytes)
        data.append(formatVersion)
        appendLittleEndian(segmentStartMs, to: &data)
        appendLittleEndian(segmentEndMs, to: &data)
        appendLittleEndian(UInt32(words.count), to: &data)

        for word in words {
            let utf8Length = word.text.utf8.count
            guard utf8Length > 0, utf8Length <= Int(UInt16.max),
                  let wordStartMs = milliseconds(from: word.startTime),
                  let wordEndMs = milliseconds(from: word.endTime),
                  let startDelta = Int32(exactly: wordStartMs - segmentStartMs),
                  let endDelta = Int32(exactly: wordEndMs - segmentStartMs)
            else { return nil }

            appendLittleEndian(UInt16(utf8Length), to: &data)
            appendLittleEndian(startDelta, to: &data)
            appendLittleEndian(endDelta, to: &data)
            data.append(word.hasLeadingSpace ? leadingSpaceFlag : 0)
        }
        return data
    }

    public static func decode(
        _ data: Data,
        for segment: TranscriptSegment
    ) -> [TimedWord]? {
        guard segment.rawText == nil,
              data.count >= headerBytes,
              let expectedStartMs = milliseconds(from: segment.startTime),
              let expectedEndMs = milliseconds(from: segment.endTime)
        else { return nil }

        let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return data.withUnsafeBytes { raw in
            guard raw[0] == formatVersion else { return nil }
            let storedStartMs = readInt64(raw, at: 1)
            let storedEndMs = readInt64(raw, at: 9)
            let wordCount = Int(readUInt32(raw, at: 17))
            guard wordCount > 0,
                  storedStartMs == expectedStartMs,
                  storedEndMs == expectedEndMs
            else { return nil }

            let (payloadBytes, payloadOverflow) = wordCount.multipliedReportingOverflow(by: entryBytes)
            let (expectedBytes, totalOverflow) = payloadBytes.addingReportingOverflow(headerBytes)
            guard !payloadOverflow, !totalOverflow, raw.count == expectedBytes else { return nil }

            return decodeEntries(
                raw: raw,
                wordCount: wordCount,
                segmentStartMs: storedStartMs,
                trimmed: trimmed)
        }
    }

    private static func decodeEntries(
        raw: UnsafeRawBufferPointer,
        wordCount: Int,
        segmentStartMs: Int64,
        trimmed: String
    ) -> [TimedWord]? {
        var utf8Cursor = trimmed.utf8.startIndex
        var offset = headerBytes
        var words: [TimedWord] = []
        words.reserveCapacity(wordCount)

        for index in 0..<wordCount {
            let utf8Length = Int(readUInt16(raw, at: offset))
            let startDelta = Int64(readInt32(raw, at: offset + 2))
            let endDelta = Int64(readInt32(raw, at: offset + 6))
            let flags = raw[offset + 10]
            offset += entryBytes

            guard utf8Length > 0, (flags & ~leadingSpaceFlag) == 0 else { return nil }
            let hasLeadingSpace = (flags & leadingSpaceFlag) != 0

            if index > 0 && hasLeadingSpace {
                guard utf8Cursor < trimmed.utf8.endIndex,
                      trimmed.utf8[utf8Cursor] == 0x20
                else { return nil }
                utf8Cursor = trimmed.utf8.index(after: utf8Cursor)
            }

            guard let endUTF8 = trimmed.utf8.index(
                utf8Cursor, offsetBy: utf8Length, limitedBy: trimmed.utf8.endIndex),
                  let startScalar = utf8Cursor.samePosition(in: trimmed.unicodeScalars),
                  let endScalar = endUTF8.samePosition(in: trimmed.unicodeScalars)
            else { return nil }

            let wordText = String(trimmed.unicodeScalars[startScalar..<endScalar])
            guard !wordText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }

            let (startMs, startOverflow) = segmentStartMs.addingReportingOverflow(startDelta)
            let (endMs, endOverflow) = segmentStartMs.addingReportingOverflow(endDelta)
            guard !startOverflow, !endOverflow else { return nil }

            words.append(TimedWord(
                text: wordText,
                startTime: Double(startMs) / 1_000.0,
                endTime: Double(endMs) / 1_000.0,
                hasLeadingSpace: hasLeadingSpace,
                isInterpolated: false))
            utf8Cursor = endUTF8
        }

        guard utf8Cursor == trimmed.utf8.endIndex else { return nil }
        return words
    }

    private static func milliseconds(from time: TimeInterval) -> Int64? {
        guard time.isFinite else { return nil }
        let scaled = (time * 1_000.0).rounded()
        guard scaled.isFinite, abs(scaled) <= maxSafeTimestampMs else { return nil }
        return Int64(scaled)
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
    }

    private static func readUInt32(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(raw[offset])
            | (UInt32(raw[offset + 1]) << 8)
            | (UInt32(raw[offset + 2]) << 16)
            | (UInt32(raw[offset + 3]) << 24)
    }

    private static func readInt32(_ raw: UnsafeRawBufferPointer, at offset: Int) -> Int32 {
        Int32(bitPattern: readUInt32(raw, at: offset))
    }

    private static func readInt64(_ raw: UnsafeRawBufferPointer, at offset: Int) -> Int64 {
        let low = UInt64(readUInt32(raw, at: offset))
        let high = UInt64(readUInt32(raw, at: offset + 4)) << 32
        return Int64(bitPattern: low | high)
    }
}
