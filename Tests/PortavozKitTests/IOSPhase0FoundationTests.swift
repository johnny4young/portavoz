import Foundation
@testable import PlatformKit
import PortavozCore
import PortavozDesignKit
import PortavozFeatureKit
import StorageKit
import SwiftUI
import XCTest

final class IOSPhase0FoundationTests: XCTestCase {
    // MARK: - PlatformKit mobile resource helpers

    func testOwnProcessResourceUsageConvertsCPUTimevalToTicksAndBack() throws {
        let user = timeval(tv_sec: 1, tv_usec: 250_000)
        let system = timeval(tv_sec: 0, tv_usec: 750_000)
        let microseconds = try XCTUnwrap(
            OwnProcessResourceUsage.totalCPUMicroseconds(user: user, system: system))
        XCTAssertEqual(microseconds, 2_000_000)

        let ticks = try XCTUnwrap(
            OwnProcessResourceUsage.ticks(microseconds: microseconds, numerator: 125, denominator: 3))
        let seconds = try XCTUnwrap(
            OwnProcessResourceUsage.seconds(ticks: ticks, numerator: 125, denominator: 3))
        XCTAssertEqual(seconds, 2.0, accuracy: 1e-6)
    }

    func testOwnProcessResourceUsageRejectsInvalidTimevalAndTimebase() {
        XCTAssertNil(OwnProcessResourceUsage.totalCPUMicroseconds(
            user: timeval(tv_sec: -1, tv_usec: 0),
            system: timeval(tv_sec: 0, tv_usec: 0)))
        XCTAssertNil(OwnProcessResourceUsage.totalCPUMicroseconds(
            user: timeval(tv_sec: 0, tv_usec: -1),
            system: timeval(tv_sec: 0, tv_usec: 0)))
        XCTAssertNil(OwnProcessResourceUsage.ticks(microseconds: 100, numerator: 0, denominator: 1))
        XCTAssertNil(OwnProcessResourceUsage.ticks(microseconds: 100, numerator: 1, denominator: 0))
        #if os(macOS)
        XCTAssertNil(OwnProcessResourceUsage.availableMemoryBytes())
        #endif
    }

    // MARK: - PortavozDesignKit contracts

    func testDesignTokensResolveLightDarkAndIncreasedContrast() {
        XCTAssertEqual(PVDesign.Tone.paper.hex(dark: false), 0xFBF7F2)
        XCTAssertEqual(PVDesign.Tone.paper.hex(dark: true), 0x121615)
        XCTAssertEqual(PVDesign.Tone.ink3.hex(dark: false, increasedContrast: false), 0x5C6763)
        XCTAssertEqual(PVDesign.Tone.ink3.hex(dark: false, increasedContrast: true), 0x46534F)
        XCTAssertEqual(PVDesign.Tone.ink3.hex(dark: true, increasedContrast: true), 0xB4BBB6)

        let resolved = ResolvedSurfaceAppearance.resolve(
            preference: .system,
            reduceTransparency: false,
            increasedContrast: true)
        XCTAssertTrue(resolved.usesSolidSurfaces)
        XCTAssertTrue(resolved.forcedBySystemAccessibility)
        XCTAssertEqual(resolved.displayedPreference, .solid)

        XCTAssertNil(PVMotion.resolved(.default, reduceMotion: true))
        XCTAssertNotNil(PVMotion.resolved(.default, reduceMotion: false))
        _ = VoicePalette.hue(at: -1, colorScheme: .light)
        _ = VoicePalette.hue(at: 100, colorScheme: .dark)
        XCTAssertEqual(PortavozMark.Strand.allCases.count, 3)
    }

    // MARK: - PortavozFeatureKit KeychainProTasteStore & DemoLibrarySeeder

    func testKeychainProTasteStoreDeduplicatesPersistsAndClears() throws {
        let secrets = VolatileSecretStore()
        let store = KeychainProTasteStore(secrets: secrets)
        XCTAssertEqual(store.usedMeetingIDs(), [])

        let first = MeetingID()
        let second = MeetingID()
        store.recordMeetingID(first)
        store.recordMeetingID(first)
        store.recordMeetingID(second)
        XCTAssertEqual(store.usedMeetingIDs(), [first, second])

        // Re-opening against the same secret store retains recorded meetings across reinstalls.
        let reopened = KeychainProTasteStore(secrets: secrets)
        XCTAssertEqual(reopened.usedMeetingIDs(), [first, second])

        // Corrupt entries are ignored without losing valid UUIDs.
        try secrets.set("\(first.rawValue.uuidString),not-a-uuid,\(second.rawValue.uuidString)", for: .proTasteMeetings)
        XCTAssertEqual(reopened.usedMeetingIDs(), [first, second])

        reopened.clear()
        XCTAssertEqual(reopened.usedMeetingIDs(), [])
    }

    func testDemoLibrarySeederPopulatesDeterministicMeetingOnce() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-seeder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = try MeetingStore(databaseURL: tempRoot.appendingPathComponent("demo.sqlite"))
        let first = await DemoLibrarySeeder.seedBaseDemo(
            into: store,
            audioRoot: tempRoot,
            includeSummary: true,
            includeAudio: true)
        let seeded = try XCTUnwrap(first)
        XCTAssertEqual(seeded.meeting.title, "Test meeting")
        XCTAssertEqual(seeded.me.isMe, true)
        XCTAssertEqual(seeded.remote.displayName, "Ana")
        XCTAssertNotNil(seeded.audioDirectory)

        let loadedDetail = try await store.detail(seeded.meeting.id)
        let detail = try XCTUnwrap(loadedDetail)
        XCTAssertEqual(detail.segments.count, 4)
        XCTAssertTrue(detail.segments.contains { $0.id == DemoLibrarySeeder.citedSegmentID })
        XCTAssertEqual(detail.summaries.count, 1)
        let cards = try await store.companionCards(for: seeded.meeting.id)
        XCTAssertEqual(cards.count, 2)

        // Second call is a no-op once meetings exist.
        let second = await DemoLibrarySeeder.seedBaseDemo(into: store, audioRoot: tempRoot)
        XCTAssertNil(second)
    }

    func testSharedFormattingHelpersProduceExpectedStrings() {
        XCTAssertEqual(ClockFormat.mmss(65), "01:05")
        XCTAssertEqual(ClockFormat.mmss(59.9, paddedMinutes: false, truncating: true), "0:59")
        XCTAssertEqual(MeetingRowTitle.display("2026-12-19 Architecture sync"), "Architecture sync")
        XCTAssertEqual(VoiceName.of(isMe: false, name: "Ana", label: "S1"), "Ana")
        XCTAssertEqual(VoiceName.of(isMe: false, name: nil, label: "S1"), "S1")
    }
}
