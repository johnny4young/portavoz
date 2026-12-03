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
            for term in ["proposal", "suggestion", "debate", "wants or plans"] {
                XCTAssertTrue(rule.contains(term), "\(recipe.id) misses \(term)")
            }
            for index in recipe.decisionSectionIndexes {
                XCTAssertTrue(rule.contains("keep it out of \(recipe.sections[index])"), recipe.id)
            }
            for index in recipe.openQuestionSectionIndexes {
                XCTAssertTrue(rule.contains("put it under \(recipe.sections[index])"), recipe.id)
            }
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
        for recipe in Recipe.all where recipe.decisionSectionIndexes.isEmpty {
            XCTAssertFalse(
                PromptFactory.summaryInstructions(recipe: recipe, targetLanguage: "es", glossary: [])
                    .contains("agreed on or settled"),
                recipe.id)
        }
    }
}
