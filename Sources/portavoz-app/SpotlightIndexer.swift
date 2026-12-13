import AppIntents
import CoreSpotlight
import CryptoKit
import Foundation
import OSLog
import PortavozCore
import StorageKit
import SwiftUI
import UniformTypeIdentifiers

/// Persists how much meeting content Portavoz shares with Spotlight and Siri.
/// Defaults to `.titleAndSummary` on fresh installations while preserving
/// `.summaryAndTranscript` on existing installations that already indexed data.
enum SpotlightIndexingPreference {
    static let key = "spotlightIndexingLevel"
    static let legacyCleanupMarkerKey = "spotlightLegacyIndexesV3CleanupComplete"

    static func current(defaults: UserDefaults = .standard) -> SpotlightIndexingLevel {
        if let raw = defaults.string(forKey: key) {
            // Fail closed if a future/unknown level is stored.
            return SpotlightIndexingLevel(rawValue: raw) ?? .titleAndDate
        }
        // Latch once on first evaluation before legacy cleanup marks itself
        // complete, so fresh installs stay at `.titleAndSummary` on launch 2+.
        let resolved: SpotlightIndexingLevel = defaults.bool(forKey: legacyCleanupMarkerKey)
            ? .summaryAndTranscript
            : .titleAndSummary
        defaults.set(resolved.rawValue, forKey: key)
        return resolved
    }

    static func set(_ level: SpotlightIndexingLevel, defaults: UserDefaults = .standard) {
        defaults.set(level.rawValue, forKey: key)
    }
}

/// Process-scoped Spotlight reconciliation. Requests coalesce, projection is
/// one consistent SQLite snapshot, and a named protected index keeps crash
/// recovery state. Nothing here is owned by a SwiftUI window.
actor SpotlightIndexer {
    enum Status: Equatable, Sendable {
        case idle
        case scheduled
        case projecting
        case publishing
        case retrying(attempt: Int)
        case failed(attempts: Int)
    }

    /// Leads the client state so an index published by an older format reindexes.
    static let indexFormat = "app-entities-v1"

    static let domain = "app.portavoz.meetings"
    static let indexName = "app.portavoz.search.v3"
    static let legacyIndexName = "app.portavoz.meetings.v2"
    static let batchSize = 500
    static var indexingAvailable: Bool { CSSearchableIndex.isIndexingAvailable() }

    private let store: MeetingStore
    private let backend: any SpotlightIndexBackend
    private let legacyCleanupState: any SpotlightLegacyCleanupState
    private let indexingLevel: @Sendable () -> SpotlightIndexingLevel
    private let enabled: Bool
    private let debounce: Duration
    private let retryDelays: [Duration]
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    private let statusChanged: @Sendable (Status, Date?) async -> Void
    private let telemetry: ResourceWorkloadTelemetry
    private let logger = Logger(subsystem: "app.portavoz", category: "Spotlight")

    private var generation = 0
    private var worker: Task<Void, Never>?
    private var forceNextReplace = false
    /// Both pre-v3 indexes are migration concerns, not recurring library
    /// work. Retain retry-on-failure, then stop waking Core Spotlight.
    private var legacyCleanupComplete = false
    private(set) var status: Status = .idle

    init(
        store: MeetingStore,
        enabled: Bool,
        backend: (any SpotlightIndexBackend)? = nil,
        legacyCleanupState: (any SpotlightLegacyCleanupState)? = nil,
        indexingLevel: @escaping @Sendable () -> SpotlightIndexingLevel = {
            .summaryAndTranscript
        },
        debounce: Duration = .milliseconds(250),
        retryDelays: [Duration] = [.seconds(1), .seconds(5)],
        telemetry: ResourceWorkloadTelemetry = .disabled,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        statusChanged: @escaping @Sendable (Status, Date?) async -> Void = { _, _ in }
    ) {
        self.store = store
        self.enabled = enabled
        self.backend = backend ?? Self.productionBackend()
        self.legacyCleanupState =
            legacyCleanupState ?? UserDefaultsSpotlightLegacyCleanupState()
        self.indexingLevel = indexingLevel
        self.debounce = debounce
        self.retryDelays = retryDelays
        self.telemetry = telemetry
        self.now = now
        self.sleep = sleep
        self.statusChanged = statusChanged
    }

    func requestReindex() {
        guard enabled else { return }
        generation += 1
        guard worker == nil else { return }
        worker = Task { await runWorker() }
    }

    /// Immediately deletes an excluded meeting's entity from Core Spotlight
    /// and schedules a reconciliation so client state stays consistent.
    func deleteMeetingEntity(_ meetingID: MeetingID) async {
        guard enabled else { return }
        // Force the next reconcile to replace even if the user re-includes
        // before debounce commits and the client-state digest matches again.
        forceNextReplace = true
        do {
            try await backend.deleteMeetingItems(ids: [meetingID])
        } catch {
            logger.error("Spotlight meeting deletion failed; falling back to reindex")
        }
        requestReindex()
    }

    /// Deterministic synchronization point for unit tests and benchmarks.
    func waitUntilIdle() async {
        while let worker {
            await worker.value
        }
    }

    private func runWorker() async {
        var attempt = 0
        var attemptedGeneration = generation

        while !Task.isCancelled {
            let targetGeneration = generation
            if targetGeneration != attemptedGeneration {
                attempt = 0
                attemptedGeneration = targetGeneration
            }
            await publish(.scheduled)
            do {
                try await sleep(debounce)
            } catch {
                await finish(status: .idle)
                return
            }
            guard targetGeneration == generation else { continue }

            let span = telemetry.begin(ResourceWorkloadDescriptor(
                workloadClass: .maintenance,
                kind: .searchIndex,
                operation: .execute))
            do {
                try await reconcile()
                attempt = 0
                telemetry.finish(span, outcome: .completed)
                guard targetGeneration == generation else { continue }
                await finish(status: .idle)
                return
            } catch is CancellationError {
                telemetry.finish(span, outcome: .cancelled)
                await finish(status: .idle)
                return
            } catch {
                telemetry.finish(span, outcome: .failed)
                attempt += 1
                logger.error("Spotlight reconciliation failed; attempt=\(attempt, privacy: .public)")
                guard attempt <= retryDelays.count else {
                    await finish(status: .failed(attempts: attempt))
                    return
                }
                let retryDelay = retryDelays[attempt - 1]
                await publish(
                    .retrying(attempt: attempt),
                    retryAt: now().addingTimeInterval(retryDelay.timeInterval))
                do {
                    try await sleep(retryDelay)
                } catch {
                    await finish(status: .idle)
                    return
                }
            }
        }
        await finish(status: .idle)
    }

    private func reconcile() async throws {
        await publish(.projecting)
        let level = indexingLevel()
        let snapshot = try await store.spotlightIndexSnapshot(level: level)
        let clientState = Self.clientState(for: snapshot, level: level)
        await publish(.publishing)
        let shouldReplace: Bool
        if forceNextReplace {
            shouldReplace = true
        } else {
            shouldReplace = try await backend.lastClientState() != clientState
        }
        if shouldReplace {
            try await backend.replace(snapshot, clientState: clientState)
            forceNextReplace = false
        }
        // Cleanup runs only after v3 is ready. A durable marker prevents later
        // reconciliations and future launches from repeating the migration.
        guard !legacyCleanupComplete else { return }
        if await legacyCleanupState.isComplete() {
            legacyCleanupComplete = true
        } else {
            try await backend.removeLegacyItems()
            await legacyCleanupState.markComplete()
            legacyCleanupComplete = true
        }
    }

    private func finish(status: Status) async {
        await publish(status)
        worker = nil
    }

    private func publish(_ status: Status, retryAt: Date? = nil) async {
        self.status = status
        await statusChanged(status, retryAt)
    }

    static func clientState(
        for snapshot: SpotlightIndexSnapshot,
        level: SpotlightIndexingLevel = .summaryAndTranscript
    ) -> Data {
        var hasher = SHA256()
        update(&hasher, string: indexFormat)
        update(&hasher, string: level.rawValue)
        for document in snapshot.meetings {
            update(&hasher, string: document.meetingID.rawValue.uuidString)
            update(&hasher, string: document.title)
            update(&hasher, date: document.startedAt)
            update(&hasher, string: document.contentDescription)
            update(&hasher, string: SpotlightEntityPresentation.meetingDate(document.startedAt))
        }
        for person in snapshot.people {
            update(&hasher, string: person.personID.rawValue.uuidString)
            update(&hasher, string: person.preferredName)
        }
        for commitment in snapshot.commitments {
            update(&hasher, string: commitment.commitmentID.rawValue.uuidString)
            update(&hasher, string: commitment.title)
            update(&hasher, optionalDate: commitment.dueAt)
            update(&hasher, string: SpotlightEntityPresentation.commitmentDueDate(
                commitment.dueAt) ?? "")
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let header = [
            indexFormat,
            String(snapshot.meetings.count),
            String(snapshot.people.count),
            String(snapshot.commitments.count)
        ].joined(separator: ":")
        return Data("\(header):\(digest)".utf8)
    }

    private static func productionBackend() -> any SpotlightIndexBackend {
        CoreSpotlightAppEntityIndexBackend()
    }

    private static func update(_ hasher: inout SHA256, string: String) {
        let data = Data(string.utf8)
        var count = UInt64(data.count).littleEndian
        withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
        hasher.update(data: data)
    }

    private static func update(_ hasher: inout SHA256, date: Date) {
        var bits = date.timeIntervalSinceReferenceDate.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
    }

    private static func update(_ hasher: inout SHA256, optionalDate: Date?) {
        update(&hasher, string: optionalDate == nil ? "nil" : "date")
        if let optionalDate {
            update(&hasher, date: optionalDate)
        }
    }
}

protocol SpotlightIndexBackend: Sendable {
    func lastClientState() async throws -> Data?
    func replace(_ snapshot: SpotlightIndexSnapshot, clientState: Data) async throws
    func deleteMeetingItems(ids: [MeetingID]) async throws
    func removeLegacyItems() async throws
}

extension SpotlightIndexBackend {
    func deleteMeetingItems(ids: [MeetingID]) async throws {
        _ = ids
    }
}

protocol SpotlightLegacyCleanupState: Sendable {
    func isComplete() async -> Bool
    func markComplete() async
}

private actor UserDefaultsSpotlightLegacyCleanupState: SpotlightLegacyCleanupState {
    private static let key = "spotlightLegacyIndexesV3CleanupComplete"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isComplete() -> Bool {
        defaults.bool(forKey: Self.key)
    }

    func markComplete() {
        defaults.set(true, forKey: Self.key)
    }
}

private actor CoreSpotlightAppEntityIndexBackend: SpotlightIndexBackend {

    func lastClientState() async throws -> Data? {
        let index = CSSearchableIndex(
            name: SpotlightIndexer.indexName,
            protectionClass: .complete)
        return try await index.fetchLastClientState()
    }

    func replace(_ snapshot: SpotlightIndexSnapshot, clientState: Data) async throws {
        // AppIntents' async CSSearchableIndex extensions do not annotate the
        // reference as Sendable. Keep it task-local instead of actor state so
        // strict Swift 6 never transfers an actor-isolated framework object.
        let index = CSSearchableIndex(
            name: SpotlightIndexer.indexName,
            protectionClass: .complete)
        index.beginBatch()
        do {
            try await index.deleteAllSearchableItems()
            for batch in snapshot.meetings.batches(of: SpotlightIndexer.batchSize) {
                try await index.indexAppEntities(
                    batch.map(SpotlightAppEntityFactory.meeting))
            }
            for batch in snapshot.people.batches(of: SpotlightIndexer.batchSize) {
                try await index.indexAppEntities(
                    batch.map(SpotlightAppEntityFactory.person))
            }
            for batch in snapshot.commitments.batches(of: SpotlightIndexer.batchSize) {
                try await index.indexAppEntities(
                    batch.map(SpotlightAppEntityFactory.commitment))
            }
        } catch {
            try? await index.endBatch(withClientState: Data("incomplete".utf8))
            throw error
        }
        try await index.endBatch(withClientState: clientState)
    }

    func deleteMeetingItems(ids: [MeetingID]) async throws {
        guard !ids.isEmpty else { return }
        let index = CSSearchableIndex(
            name: SpotlightIndexer.indexName,
            protectionClass: .complete)
        try await index.deleteAppEntities(
            identifiedBy: ids.map { $0.rawValue.uuidString },
            ofType: PortavozMeetingEntity.self)
    }

    func removeLegacyItems() async throws {
        try await removeLegacySpotlightItems()
    }
}

enum SpotlightAppEntityFactory {
    static func meeting(_ document: SpotlightDocument) -> PortavozMeetingEntity {
        PortavozMeetingEntity(
            id: document.meetingID.rawValue.uuidString,
            title: document.title,
            dateDescription: SpotlightEntityPresentation.meetingDate(document.startedAt),
            startedAt: document.startedAt,
            searchableContent: document.contentDescription)
    }

    static func person(_ document: SpotlightPersonDocument) -> PortavozPersonEntity {
        PortavozPersonEntity(
            id: document.personID.rawValue.uuidString,
            name: document.preferredName)
    }

    static func commitment(
        _ document: SpotlightCommitmentDocument
    ) -> PortavozCommitmentEntity {
        PortavozCommitmentEntity(
            id: document.commitmentID.rawValue.uuidString,
            title: document.title,
            dueDescription: SpotlightEntityPresentation.commitmentDueDate(document.dueAt),
            dueAt: document.dueAt)
    }
}

private enum SpotlightEntityPresentation {
    static func meetingDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func commitmentDueDate(_ date: Date?) -> String? {
        date?.formatted(date: .abbreviated, time: .omitted)
    }
}

private func removeLegacySpotlightItems() async throws {
    let legacyIndex = CSSearchableIndex(
        name: SpotlightIndexer.legacyIndexName,
        protectionClass: .complete)
    legacyIndex.beginBatch()
    do {
        try await legacyIndex.deleteAllSearchableItems()
    } catch {
        try? await legacyIndex.endBatch(withClientState: Data("incomplete".utf8))
        throw error
    }
    // A deliberately foreign state makes an older app rebuild instead of
    // believing its now-empty v2 index is current after a downgrade.
    try await legacyIndex.endBatch(withClientState: Data("migrated-to-v3".utf8))
    try await CSSearchableIndex.default().deleteSearchableItems(
        withDomainIdentifiers: [SpotlightIndexer.domain])
}

private extension Array {
    func batches(of size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { start in
            self[start..<Swift.min(start + size, count)]
        }
    }
}

extension AppServices {
    func setMeetingExcludedFromSpotlight(_ excluded: Bool, meetingID: MeetingID) async {
        do {
            try await store.setExcludeFromSystemIndex(excluded, for: meetingID)
            if excluded {
                await spotlightIndexer.deleteMeetingEntity(meetingID)
            } else {
                await spotlightIndexer.requestReindex()
            }
        } catch {
            Logger(subsystem: "app.portavoz", category: "Spotlight")
                .error("Failed to update Spotlight exclusion flag for meeting")
        }
    }
}

/// Settings › Data & privacy control for what Portavoz shares with macOS
/// Spotlight and Siri. Changing the level triggers an immediate reindex.
struct SpotlightPrivacySection: View {
    @Environment(AppServices.self) private var services
    @State private var level = SpotlightIndexingPreference.current()

    var body: some View {
        Section("Spotlight & Siri") {
            Picker("What Spotlight and Siri see", selection: levelBinding) {
                Text("Title and date only").tag(SpotlightIndexingLevel.titleAndDate)
                Text("Title and summary").tag(SpotlightIndexingLevel.titleAndSummary)
                Text("Summary and transcript").tag(SpotlightIndexingLevel.summaryAndTranscript)
            }
            .accessibilityIdentifier("settings-spotlight-level-picker")
            Text(levelDescription)
                .font(.caption)
                .foregroundStyle(.ink3)
                .accessibilityIdentifier("settings-spotlight-level-description")
        }
    }

    private var levelBinding: Binding<SpotlightIndexingLevel> {
        Binding(
            get: { level },
            set: { newLevel in
                level = newLevel
                SpotlightIndexingPreference.set(newLevel)
                let indexer = services.spotlightIndexer
                Task { await indexer.requestReindex() }
            })
    }

    private var levelDescription: String {
        switch level {
        case .titleAndDate:
            L10n.text("Only meeting titles and dates are shared with Spotlight and Siri.")
        case .titleAndSummary:
            L10n.text("Meeting titles, dates, and summaries are indexed. Transcript lines stay out of Spotlight.")
        case .summaryAndTranscript:
            L10n.text("Meeting titles, summaries, and the opening transcript lines are indexed in Spotlight.")
        }
    }
}
