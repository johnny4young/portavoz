import Foundation
import PortavozCore
import StorageKit

/// The narrow persistence port required by meeting lifecycle mutations.
///
/// Keeping this protocol smaller than `MeetingStore` lets use-case tests prove
/// delegation and error propagation without constructing a database. The real
/// store remains the only production adapter.
public protocol MeetingLifecycleStore: Sendable {
    func delete(_ id: MeetingID) async throws
    func delete(_ id: MeetingID, at deletedAt: Date) async throws
    func restore(_ id: MeetingID) async throws
}

extension MeetingStore: MeetingLifecycleStore {}

/// Cohesive composition value for the meeting lifecycle commands.
public struct MeetingLifecycleUseCases: Sendable {
    public let delete: DeleteMeeting
    public let restore: RestoreMeeting

    public init(store: any MeetingLifecycleStore, acquisition: (any AudioImportFiles)? = nil) {
        delete = DeleteMeeting(store: store)
        restore = RestoreMeeting(store: store, acquisition: acquisition)
    }
}

/// Moves a meeting to Recently Deleted without removing its aggregate.
public struct DeleteMeeting: ApplicationUseCase {
    private let store: any MeetingLifecycleStore

    public init(store: any MeetingLifecycleStore) {
        self.store = store
    }

    public func execute(_ request: MeetingID) async throws {
        try await store.delete(request)
    }

    public func callAsFunction(_ id: MeetingID, at deletedAt: Date) async throws {
        try await store.delete(id, at: deletedAt)
    }
}

/// Restores a tombstoned meeting and all child projections.
public struct RestoreMeeting: ApplicationUseCase {
    private let store: any MeetingLifecycleStore
    private let acquisition: (any AudioImportFiles)?

    public init(store: any MeetingLifecycleStore, acquisition: (any AudioImportFiles)? = nil) {
        self.store = store
        self.acquisition = acquisition
    }

    public func execute(_ request: MeetingID) async throws {
        if let acquisition {
            try await acquisition.withAcquisitionAccess { try await store.restore(request) }
        } else {
            try await store.restore(request)
        }
    }
}
