import PortavozCore
import SwiftUI
import PortavozFeatureKit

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
                guard !services.usesTemporaryMeetingStore else { return }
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
            L10n.text("Meeting titles, dates and summaries, plus names and commitments. Transcripts stay out.")
        case .summaryAndTranscript:
            L10n.text("Meeting titles, dates, summaries and opening transcript lines, plus names and commitments.")
        }
    }
}
