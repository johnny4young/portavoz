import Foundation

/// Process-shared ownership for semantic corpus backfill.
///
/// Library search may request one opportunistic batch while background
/// maintenance or explicit benchmark preparation requests a complete drain.
/// Only one backfill flight can execute at a time: redundant Library requests
/// are coalesced, while a complete drain waits behind an already-running
/// bounded batch and then continues from durable missing rows.
public actor SemanticCorpusIndexingCoordinator {
    private enum Demand: Sendable {
        case bounded(limit: Int)
        case complete(batchSize: Int)

        var isComplete: Bool {
            if case .complete = self { return true }
            return false
        }
    }

    private struct Flight {
        let id: UUID
        let demand: Demand
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<SemanticCorpusIndexingResult, Error>]
        var drainingWaiter: CheckedContinuation<SemanticCorpusIndexingResult, Error>?
        var isCancelling = false
        var cancelledBeforeRegister: Set<UUID>
        var completed: Result<SemanticCorpusIndexingResult, Error>?
    }

    private let operation: IndexSemanticCorpus
    private var active: Flight?
    private var completeDemandCount = 0

    public init(operation: IndexSemanticCorpus) {
        self.operation = operation
    }

    /// Advances at most one batch. If any backfill is already active, the
    /// request is represented by that durable work and no second flight is
    /// queued. Exact FTS and already-indexed semantic rows remain available.
    public func nextBatch(
        using embedder: any SemanticTextEmbedding,
        limit: Int = 512
    ) async throws -> SemanticCorpusIndexingResult {
        guard limit > 0 else {
            throw SemanticCorpusIndexingError.invalidBatchSize
        }
        guard active == nil, completeDemandCount == 0 else {
            return .empty
        }
        return try await startAndAwait(
            demand: .bounded(limit: limit),
            using: embedder)
    }

    /// Drains every currently missing row. A complete caller joins an active
    /// flight instead of duplicating it, then continues until the corpus is
    /// complete. While this demand exists, new bounded requests coalesce.
    public func all(
        using embedder: any SemanticTextEmbedding,
        batchSize: Int = 256
    ) async throws -> SemanticCorpusIndexingResult {
        guard batchSize > 0 else {
            throw SemanticCorpusIndexingError.invalidBatchSize
        }

        completeDemandCount += 1
        defer { completeDemandCount -= 1 }

        var result = SemanticCorpusIndexingResult.empty
        while let flight = active {
            if flight.isCancelling {
                await flight.task.value
                try Task.checkCancellation()
                continue
            }
            result += try await awaitFlight(flight)
            try Task.checkCancellation()
            if flight.demand.isComplete {
                return result
            }
        }

        result += try await startAndAwait(
            demand: .complete(batchSize: batchSize),
            using: embedder)
        return result
    }

    private func startAndAwait(
        demand: Demand,
        using embedder: any SemanticTextEmbedding
    ) async throws -> SemanticCorpusIndexingResult {
        let flightID = UUID()
        let operation = operation
        let task = Task(priority: .utility) {
            let outcome: Result<SemanticCorpusIndexingResult, Error>
            do {
                let result: SemanticCorpusIndexingResult
                switch demand {
                case .bounded(let limit):
                    result = try await operation.nextBatch(
                        using: embedder,
                        limit: limit)
                case .complete(let batchSize):
                    result = try await operation.all(
                        using: embedder,
                        batchSize: batchSize)
                }
                outcome = .success(result)
            } catch {
                outcome = .failure(error)
            }
            self.finishFlight(id: flightID, outcome: outcome)
        }
        let flight = Flight(
            id: flightID,
            demand: demand,
            task: task,
            waiters: [:],
            drainingWaiter: nil,
            cancelledBeforeRegister: [],
            completed: nil)
        active = flight
        return try await awaitFlight(flight)
    }

    private func awaitFlight(
        _ flight: Flight
    ) async throws -> SemanticCorpusIndexingResult {
        try Task.checkCancellation()
        guard active?.id == flight.id else { return .empty }
        let waiterID = UUID()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                registerWaiter(
                    waiterID,
                    flightID: flight.id,
                    continuation: continuation)
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(waiterID, flightID: flight.id)
            }
        }
    }

    private func registerWaiter(
        _ waiterID: UUID,
        flightID: UUID,
        continuation: CheckedContinuation<SemanticCorpusIndexingResult, Error>
    ) {
        guard var flight = active, flight.id == flightID else {
            continuation.resume(returning: .empty)
            return
        }
        if let completed = flight.completed {
            continuation.resume(with: completed)
            return
        }
        let cancelled = Task.isCancelled || flight.cancelledBeforeRegister.remove(waiterID) != nil
        if cancelled {
            if flight.waiters.isEmpty, !flight.isCancelling {
                flight.isCancelling = true
                flight.drainingWaiter = continuation
                active = flight
                flight.task.cancel()
            } else {
                active = flight
                continuation.resume(throwing: CancellationError())
            }
            return
        }
        flight.waiters[waiterID] = continuation
        active = flight
    }

    private func cancelWaiter(
        _ waiterID: UUID,
        flightID: UUID
    ) {
        guard var flight = active, flight.id == flightID else { return }
        guard let continuation = flight.waiters.removeValue(forKey: waiterID) else {
            flight.cancelledBeforeRegister.insert(waiterID)
            active = flight
            return
        }
        if flight.waiters.isEmpty, !flight.isCancelling {
            // Last waiter left: cancel the flight and wait for teardown so
            // `active` is cleared before returning CancellationError.
            flight.isCancelling = true
            flight.drainingWaiter = continuation
            active = flight
            flight.task.cancel()
        } else {
            // Other waiters remain: resume only this cancelled waiter now so it
            // does not block behind the ongoing shared backfill.
            active = flight
            continuation.resume(throwing: CancellationError())
        }
    }

    private func finishFlight(
        id flightID: UUID,
        outcome: Result<SemanticCorpusIndexingResult, Error>
    ) {
        guard var flight = active, flight.id == flightID else { return }
        flight.completed = outcome
        active = nil
        for continuation in flight.waiters.values {
            continuation.resume(with: outcome)
        }
        flight.drainingWaiter?.resume(throwing: CancellationError())
    }
}
