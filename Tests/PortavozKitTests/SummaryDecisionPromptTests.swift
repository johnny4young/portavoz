import PortavozCore
import XCTest

@testable import IntelligenceKit

final class SummaryDecisionPromptTests: XCTestCase {
    /// Proposals and debates filed as decisions were the observed failure: every
    /// decision-bearing recipe must define agreement and route unresolved ideas.
    func testDecisionSectionsAdmitOnlyAgreedOutcomes() throws {
        for recipe in Recipe.all where !recipe.decisionSectionIndexes.isEmpty {
            let spanish = PromptFactory.summaryInstructions(
                recipe: recipe, targetLanguage: "es", glossary: [])
            let rule = try XCTUnwrap(
                spanish.split(separator: "\n").first { $0.contains("agreed on or settled") },
                recipe.id)
            for term in ["proposal", "suggestion", "debate"] {
                XCTAssertTrue(rule.contains(term), "\(recipe.id) misses \(term)")
            }
            for index in recipe.decisionSectionIndexes {
                XCTAssertTrue(rule.contains("keep it out of \(recipe.sections[index])"), recipe.id)
            }
            for index in recipe.openQuestionSectionIndexes {
                XCTAssertTrue(
                    rule.contains("put it under \(recipe.sections[index]) only while it stays unresolved"),
                    recipe.id)
            }
            // Commitments stay action items instead of being pulled into either section.
            XCTAssertTrue(rule.contains("commitment someone takes on is an action item"), recipe.id)
            if recipe.openQuestionSectionIndexes.isEmpty {
                XCTAssertFalse(rule.contains("put it under"), recipe.id)
            }
            // The rule is the same whatever the output language.
            XCTAssertTrue(
                PromptFactory.summaryInstructions(
                    recipe: recipe, targetLanguage: "en", glossary: [], detail: .detailed)
                    .contains(rule),
                recipe.id)
        }
        // Built-in templates only: custom headings are never classified.
        let custom = try XCTUnwrap(Recipe.custom(
            name: "Custom", sectionsText: "Decisions\nOpen Questions", instructions: ""))
        for recipe in Recipe.all.filter({ $0.decisionSectionIndexes.isEmpty }) + [custom] {
            XCTAssertFalse(
                PromptFactory.summaryInstructions(recipe: recipe, targetLanguage: "es", glossary: [])
                    .contains("agreed on or settled"),
                recipe.id)
        }
    }
}
