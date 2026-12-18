import ModelStoreKit
import XCTest

final class ModelCreditsTests: XCTestCase {
    /// Research pins the app never offers for download stay uncredited, as
    /// Settings lists only what the app downloads.
    private static let uncreditedResearchPins: Set<String> = [
        // CLI-only live challenger (`bench-live --engine nemotron-latin-1120`);
        // its OpenMDW attribution review is still pending.
        ModelCatalog.nemotronLatin1120.id,
        // Evaluation-only summary challengers, installed only by an explicit
        // `--mlx-smoke` bench run.
        ModelCatalog.mlxQwen35Point8BChallenger.id,
        ModelCatalog.mlxQwen35TwoBChallenger.id,
    ]

    func testEveryDownloadableModelIsCreditedFromItsPinnedSource() async {
        let credits = ModelCatalog.credits
        XCTAssertEqual(Set(credits.map(\.id)).count, credits.count)
        let pinned = Set(ModelCatalog.all.map(\.id))
        XCTAssertTrue(Self.uncreditedResearchPins.isSubset(of: pinned), "stale exclusion")
        XCTAssertEqual(
            Set(credits.map(\.id)),
            pinned.subtracting(Self.uncreditedResearchPins),
            "every downloadable pin needs a credit in the same change")
        for descriptor in [ModelCatalog.parakeetTdtV3, ModelCatalog.speakerDiarization] {
            XCTAssertEqual(descriptor.license, "CC-BY-4.0")
        }
        for descriptor in ModelCatalog.all where descriptor.license.hasPrefix("CC-BY") {
            XCTAssertFalse(
                Self.uncreditedResearchPins.contains(descriptor.id),
                "CC-BY requires attribution: \(descriptor.id)")
        }
        for credit in credits {
            let descriptor = ModelCatalog.all.first { $0.id == credit.id }
            XCTAssertEqual(credit.license, descriptor?.license)
        }
        let parakeet = credits.first { $0.id == ModelCatalog.parakeetTdtV3.id }
        XCTAssertEqual(parakeet?.creator, "NVIDIA")
        XCTAssertEqual(parakeet?.source.absoluteString,
                       "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml")
        for credit in credits {
            XCTAssertFalse(credit.source.absoluteString.contains("/resolve/"), "link the repository, not a file")
        }
    }
}
