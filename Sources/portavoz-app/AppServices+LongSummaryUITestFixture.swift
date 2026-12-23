import Foundation
import PortavozCore

/// `-seed-long-summary`: more sections, bullets and to-dos than the Executive
/// Brief shows, so every "+N more" is on screen.
enum MeetingLongSummaryFixture {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-seed-long-summary")
    }

    /// Appended to the seeded summary; empty without the argument.
    static var markdownSections: String {
        guard isRequested else { return "" }
        return """


            ## Risks
            - The vendor may deliver late.
            - There is not enough GPU quota for the tests.
            - The installer is growing too large.
            - The model license is still unreviewed.
            - The support team has not been told.

            ## Questions
            - Who approves the pilot?

            ## Metrics
            - The latency target is two seconds.

            ## Agreements
            - The retrospective moves to October.
            """
    }

    static func actionItems(ownerID: SpeakerID) -> [ActionItem] {
        guard isRequested else { return [] }
        let texts = [
            "Confirm the pilot group", "Draft the release notes", "Book the load test",
            "Review the model license", "Brief the support team"
        ]
        return texts.enumerated().map { index, text in
            ActionItem(
                id: UUID(uuidString: "B5A00000-0000-4000-8000-00000000010\(index + 1)")!,
                text: text, ownerSpeakerID: ownerID)
        }
    }
}
