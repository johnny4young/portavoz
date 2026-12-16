import PortavozCore
import XCTest

@testable import portavoz_app

final class RegenerationRecipeTests: XCTestCase {
    private let custom = Recipe(id: "custom-standup", displayName: "Standup", sections: ["Blockers"], instructions: "")

    func testARegenerationNobodyAskedForFallsBackQuietlyWhenProRefusesTheCustomRecipe() {
        var paywallChecks = 0
        let resolved = RegenerationRecipe.resolve(
            chosen: nil,
            current: custom,
            checkAccess: { _ in paywallChecks += 1; return false },
            admitsQuietly: { _ in false })
        XCTAssertEqual(resolved?.id, Recipe.general.id)
        XCTAssertEqual(paywallChecks, 0, "an implicit regeneration never opens the paywall")
    }

    func testARegenerationNobodyAskedForKeepsTheCustomRecipeWhenProAdmitsIt() {
        let resolved = RegenerationRecipe.resolve(
            chosen: nil, current: custom, checkAccess: { _ in false }, admitsQuietly: { _ in true })
        XCTAssertEqual(resolved?.id, custom.id)
    }

    func testAChosenRecipeStillAsksWithThePaywall() {
        var paywallChecks = 0
        let refused = RegenerationRecipe.resolve(
            chosen: custom,
            current: nil,
            checkAccess: { _ in paywallChecks += 1; return false },
            admitsQuietly: { _ in true })
        XCTAssertNil(refused)
        XCTAssertEqual(paywallChecks, 1)
        let general = RegenerationRecipe.resolve(
            chosen: .general, current: custom, checkAccess: { _ in false }, admitsQuietly: { _ in false })
        XCTAssertEqual(general?.id, Recipe.general.id)
    }
}
