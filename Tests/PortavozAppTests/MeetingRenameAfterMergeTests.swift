import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

/// A rename can stay open while a merge commits. Its copy of the meeting still
/// names the audio of the first part alone.
@MainActor
final class MeetingRenameAfterMergeTests: XCTestCase {
    func testLibraryRenameKeepsTheMergedAudio() async throws {
        try await assertRenameKeepsTheMerge { services, stale in
            let library = services.makeLibraryModel()
            return { await library.send(.confirmRename(stale, title: "Renamed")) }
        }
    }

    func testMeetingDetailRenameKeepsTheMergedAudio() async throws {
        try await assertRenameKeepsTheMerge { services, stale in
            var renamed = stale
            renamed.title = "Renamed"
            return { [renamed] in try await services.renameMeetingDetailMeeting(renamed) }
        }
    }

    private func assertRenameKeepsTheMerge(
        _ open: (AppServices, Meeting) async throws -> (() async throws -> Void)
    ) async throws {
        let services = try AppServices(arguments: ["-use-temp-store"], environment: [:])
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let parts = [0.0, 180].map {
            Meeting(
                title: "Sync", startedAt: base.addingTimeInterval($0), endedAt: base.addingTimeInterval($0 + 60),
                audioDirectory: "Audio/\(Int($0))", lifecycleState: .ready)
        }
        for part in parts { try await services.store.save(part) }
        let loaded = try await services.store.liveMeeting(parts[0].id)
        let confirm = try await open(services, XCTUnwrap(loaded))

        let result = try await services.store.mergeMeeting(MeetingMergeCommitRequest(
            sourceID: parts[1].id, targetID: parts[0].id, offsetSeconds: 60, mergedAudioDuration: 120,
            newAudioDirectory: "Audio/merged", audioAssets: [], expectedTargetRevision: 0,
            expectedSourceRevision: 0, syncExposure: .meetings([])))
        try await confirm()

        let stored = try await services.store.liveMeeting(parts[0].id)
        XCTAssertEqual(stored?.title, "Renamed")
        XCTAssertEqual(stored?.audioDirectory, "Audio/merged")
        XCTAssertEqual(stored?.endedAt, base.addingTimeInterval(120))
        XCTAssertEqual(stored?.transcriptRevision, result.newTranscriptRevision)
    }
}
