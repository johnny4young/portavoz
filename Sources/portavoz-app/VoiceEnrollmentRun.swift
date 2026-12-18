import Observation

/// One voice enrollment at a time: a new run waits until a cancelled one has released the
/// microphone, and a cancelled run that finishes late never clears a newer run's state.
@MainActor
@Observable
final class VoiceEnrollmentRun {
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func start(_ operation: @escaping @MainActor () async -> Void) {
        let previous = task
        previous?.cancel()
        generation += 1
        let current = generation
        isRunning = true
        task = Task { [weak self] in
            await previous?.value
            if !Task.isCancelled { await operation() }
            guard let self, self.generation == current else { return }
            self.isRunning = false
            self.task = nil
        }
    }

    func cancel() {
        task?.cancel()
        generation += 1
        isRunning = false
    }
}
