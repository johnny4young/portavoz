import XCTest

extension ArchitectureDependencyTests {
    // SwiftUI's Divider ignores Increase Contrast; only menu separators keep it.
    func testContentHairlinesFollowIncreaseContrast() throws {
        let menuSeparators = [
            "AskMemoryView": 0,
            "AskTopicDecisionChangesView": 0,
            "AskTopicMemoryView": 0,
            "AudioImportQueueView": 0,
            "CommandPalette": 0,
            "HomeView": 0,
            "MeetingGeneratedDocumentSection": 2,
            "MenuBarView": 0,
            "OnboardingView": 0,
            "RecordingToolbar": 0
        ]
        for (view, expected) in menuSeparators {
            let source = SwiftSourceScanner.codeOnly(
                try Self.contents(of: "Sources/portavoz-app/\(view).swift"))
            XCTAssertEqual(source.matches(of: /\bDivider\(\)/).count, expected, view)
            if view == "MenuBarView" {
                XCTAssertTrue(source.contains("PVDivider()"), view)
            }
        }
    }
}
