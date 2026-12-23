import Foundation
import PortavozCore
import StorageKit
import Testing

@testable import portavoz_app

@Suite
@MainActor
struct SystemIndexPrivacyMonitorTests {
    @Test(.timeLimit(.minutes(1)))
    func hidingAMeetingRebuildsSystemSearch() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "HR review", startedAt: Date(timeIntervalSince1970: 1_790_000_000))
        try await store.save(meeting)
        let (changes, continuation) = AsyncStream<Void>.makeStream()
        let monitor = SystemIndexPrivacyMonitor(store: store) { continuation.yield() }
        // The monitor skips the state it starts from, so change it until one arrives.
        let toggling = Task {
            var excluded = false
            while !Task.isCancelled {
                excluded.toggle()
                try await store.setExcludeFromSystemIndex(excluded, for: meeting.id)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        toggling.cancel()
        withExtendedLifetime(monitor) {}
    }
}
