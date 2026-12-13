/// Runs a best-effort provenance write outside the caller's cancellation.
/// GRDB refuses to write under a cancelled task, so a `.cancelled` run
/// recorded from the cancelled task itself would be silently lost.
func persistDetachedFromCancellation(
    _ write: @escaping @Sendable () async throws -> Void
) async {
    await Task.detached(priority: .utility) {
        try? await write()
    }.value
}
