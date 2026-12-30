import ApplicationKit
import Foundation
import Observation

/// The apps a per-app system tap captures, including call apps that open after Start.
@MainActor
@Observable
final class RecordingTappedAppsModel {
    private(set) var apps: [String] = []
    /// A late report from an ended or switched capture never lands on the next one.
    @ObservationIgnored private var generation = 0

    func apply(_ apps: [String], session: (any StartRecordingSession)? = nil) {
        generation &+= 1
        self.apps = apps
        let current = generation
        session?.setTappedMeetingAppsHandler { [weak self] updated in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current, self.apps != updated else { return }
                    self.apps = updated
                }
            }
        }
    }
}
