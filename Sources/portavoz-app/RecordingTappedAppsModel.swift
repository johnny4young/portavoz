import ApplicationKit
import Foundation
import Observation

/// Tracks which meeting apps the active per-app system tap is capturing, so
/// late-opening call apps appear live without exposing session wiring to views.
@MainActor
@Observable
final class RecordingTappedAppsModel {
    private(set) var apps: [String] = []
    /// A late report from an ended or switched capture never overwrites the next state.
    @ObservationIgnored private var generation = 0

    func apply(
        _ initial: [String],
        session: (any StartRecordingSession)?
    ) {
        stopFollowing()
        apps = initial
        let current = generation
        // The main queue keeps reports in order, so a rapid join sequence never lands stale.
        session?.setTappedMeetingAppsHandler { [weak self] updated in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current, self.apps != updated else { return }
                    self.apps = updated
                }
            }
        }
    }

    func clear() {
        stopFollowing()
        if !apps.isEmpty { apps = [] }
    }

    func stopFollowing() {
        generation &+= 1
    }
}
