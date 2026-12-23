import OSLog
import StorageKit

/// Rebuilds system search when a meeting must leave it because of a change this
/// app did not make: another Mac excluded, deleted or merged it.
@MainActor
final class SystemIndexPrivacyMonitor {
    private let task: Task<Void, Never>

    init(store: MeetingStore, onChange: @escaping @MainActor () -> Void) {
        task = Task {
            do {
                // Launch already reconciles what the first value describes.
                for try await _ in store.observeMeetingsHiddenFromSystemIndex().dropFirst() { onChange() }
            } catch is CancellationError {
            } catch {
                Logger(subsystem: "app.portavoz.mac", category: "spotlight")
                    .error("Hidden meeting observation ended: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    deinit { task.cancel() }
}
