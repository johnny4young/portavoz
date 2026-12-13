import Foundation
import GRDB

/// Counts the read statements (`SELECT`/`WITH`) one operation issues, so
/// query-budget tests pin round trips rather than timings.
final class SQLReadStatementCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var statements = 0

    var readStatementCount: Int {
        lock.withLock { statements }
    }

    func record(_ event: Database.TraceEvent) {
        guard case .statement(let statement) = event else { return }
        let sql = statement.sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard sql.hasPrefix("SELECT") || sql.hasPrefix("WITH") else { return }
        lock.withLock { statements += 1 }
    }

    /// Traces only `operation`; tracing is switched off again even when it throws.
    static func measure<Value>(
        _ database: any DatabaseWriter,
        during operation: () async throws -> Value
    ) async throws -> (value: Value, readStatements: Int) {
        let counter = SQLReadStatementCounter()
        try await database.write { db in
            db.trace(options: .statement) { counter.record($0) }
        }
        let value: Value
        do {
            value = try await operation()
        } catch {
            try await database.write { db in db.trace(options: []) }
            throw error
        }
        try await database.write { db in db.trace(options: []) }
        return (value, counter.readStatementCount)
    }
}
