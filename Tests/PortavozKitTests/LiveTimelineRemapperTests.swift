import Foundation
import os
import PortavozCore
import TranscriptionKit
import XCTest

final class LiveTimelineRemapperTests: XCTestCase {
    func testSingle512FrameEvictionAt48kHzIsDetectedWithSubSampleToleranceAndZeroDrift() {
        var remapper = LiveTimelineRemapper()
        let rate = 48_000.0
        let step = 512.0 / rate
        let meetingID = MeetingID()

        // Feed 10 chunks, skipping chunk 3 and chunk 7 (each a single 10.67 ms eviction).
        var expectedFileTimes: [(fed: TimeInterval, file: TimeInterval)] = []
        var fed: TimeInterval = 0
        for index in 0..<10 {
            if index == 3 || index == 7 { continue }
            let fileTime = Double(index) * step
            let chunk = AudioChunk(
                channel: .system,
                samples: [Float](repeating: 0.1, count: 512),
                sampleRate: rate,
                timestamp: fileTime)
            remapper.observe(chunk)
            expectedFileTimes.append((fed: fed, file: fileTime))
            fed += step
        }

        for pair in expectedFileTimes {
            let segment = TranscriptSegment(
                meetingID: meetingID,
                channel: .system,
                text: "word",
                startTime: pair.fed,
                endTime: pair.fed + step,
                isFinal: true)
            let mapped = remapper.remap(segment)
            XCTAssertEqual(mapped.startTime, pair.file, accuracy: 1e-6)
            XCTAssertEqual(mapped.endTime, pair.file + step, accuracy: 1e-6)
        }
    }

    func test20SecondPaddingBurstEvictionRemapsSubsequentSpeechToExactFileTime() {
        var remapper = LiveTimelineRemapper()
        let rate = 48_000.0
        let step = 4096.0 / rate
        // Consumer observes first 2 chunks, then misses 20 s of evicted padding chunks,
        // then resumes at file time 20.0 + 2 * step.
        remapper.observe(AudioChunk(
            channel: .system, samples: [Float](repeating: 0.1, count: 4096),
            sampleRate: rate, timestamp: 0))
        remapper.observe(AudioChunk(
            channel: .system, samples: [Float](repeating: 0.1, count: 4096),
            sampleRate: rate, timestamp: step))
        let resumeFileTime = 20.0 + 2 * step
        remapper.observe(AudioChunk(
            channel: .system, samples: [Float](repeating: 0.2, count: 4096),
            sampleRate: rate, timestamp: resumeFileTime))

        let segment = TranscriptSegment(
            meetingID: MeetingID(),
            channel: .system,
            text: "After gap",
            startTime: 2 * step,
            endTime: 3 * step,
            isFinal: true)
        let mapped = remapper.remap(segment)
        XCTAssertEqual(mapped.startTime, resumeFileTime, accuracy: 1e-6)
        XCTAssertEqual(mapped.endTime, resumeFileTime + step, accuracy: 1e-6)
    }

    func testBoundedLiveAudioFeedsDistinguishesPaddingEvictionsFromRealAudioDropsAndUsesDurationSizedSystemCapacity() {
        XCTAssertEqual(BoundedLiveAudioFeeds.defaultCapacity(for: .system), 1_024)
        XCTAssertEqual(BoundedLiveAudioFeeds.defaultCapacity(for: .microphone), 128)

        let droppedRealChannels = OSAllocatedUnfairLock<[AudioChannel]>(initialState: [])
        let feeds = BoundedLiveAudioFeeds(
            channels: [.system],
            capacityPerChannel: 4,
            onRealAudioDropped: { channel in
                droppedRealChannels.withLock { $0.append(channel) }
            })

        // Fill with 4 padding chunks, then push 6 more padding chunks -> 6 padding evictions, 0 real drops.
        for index in 0..<10 {
            feeds.yield(AudioChunk(
                channel: .system,
                samples: [Float](repeating: 0, count: 512),
                sampleRate: 48_000,
                timestamp: Double(index) * (512.0 / 48_000.0),
                isPadding: true))
        }
        XCTAssertEqual(feeds.dropCounts(for: .system), .init(realAudio: 0, padding: 6))
        XCTAssertTrue(droppedRealChannels.withLock { $0.isEmpty })

        // Fill buffer with 4 real chunks (evicts the 4 buffered padding chunks -> still 0 real drops).
        for index in 10..<14 {
            feeds.yield(AudioChunk(
                channel: .system,
                samples: [Float](repeating: 0.2, count: 512),
                sampleRate: 48_000,
                timestamp: Double(index) * (512.0 / 48_000.0),
                isPadding: false))
        }
        XCTAssertEqual(feeds.dropCounts(for: .system), .init(realAudio: 0, padding: 10))
        XCTAssertTrue(droppedRealChannels.withLock { $0.isEmpty })

        // Pushing 1 more chunk now evicts a real audio chunk -> realAudio == 1 and callback fires.
        feeds.yield(AudioChunk(
            channel: .system,
            samples: [Float](repeating: 0.3, count: 512),
            sampleRate: 48_000,
            timestamp: 14.0 * (512.0 / 48_000.0),
            isPadding: false))
        XCTAssertEqual(feeds.dropCounts(for: .system), .init(realAudio: 1, padding: 10))
        XCTAssertEqual(droppedRealChannels.withLock { $0 }, [.system])
    }
}
