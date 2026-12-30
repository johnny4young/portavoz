import ApplicationKit
import Foundation
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class ModelMemoryGuidanceTests: XCTestCase {
    func testRealProviderProbeUsesBinaryMemoryWithoutOverflowOrRoundingUp() async {
        let gib = AppModelMemoryCapacity.gibibyte
        for (bytes, expected) in [(0, 0), (8 * gib - 1, 7), (8 * gib, 8),
                                  (8 * gib + 1, 8), (16 * gib, 16), (UInt64.max, 17_179_869_183)] {
            let probe = AppLocalSummaryProviderProbe(
                appleOnDeviceAvailable: false, usesTemporaryStore: false,
                capacity: .init(bytes: bytes), freeDiskGB: { 100 }, localOllama: { .unavailable })
            let discovery = await DiscoverLocalSummaryProviders(probe: probe).execute(())
            XCTAssertEqual(discovery.profile.memoryGB, expected)
            XCTAssertEqual(discovery.recommendation.selection?.engine, expected >= 8 ? .mlx : nil)
        }
    }

    func testAMacWithRoomOnlyForCompactStillGetsTheBuiltInEngine() async {
        for (disk, installed, eligible) in [(3, false, false), (5, false, true), (1, true, true)] {
            let probe = AppLocalSummaryProviderProbe(
                appleOnDeviceAvailable: false, usesTemporaryStore: false,
                capacity: .init(bytes: 64 * AppModelMemoryCapacity.gibibyte),
                hasInstalledBuiltInModel: installed,
                freeDiskGB: { disk }, localOllama: { .unavailable })
            let discovery = await DiscoverLocalSummaryProviders(probe: probe).execute(())
            XCTAssertEqual(discovery.recommendation.selection?.engine, eligible ? .mlx : nil, "\(disk) GB")
        }
    }

    func testUnansweredVolumeQueryIsUnknownDiskNotAFullOne() {
        XCTAssertNil(AppLocalSummaryProviderProbe.freeDiskGB(availableBytes: nil))
        XCTAssertNil(AppLocalSummaryProviderProbe.freeDiskGB(availableBytes: 0))
        XCTAssertEqual(AppLocalSummaryProviderProbe.freeDiskGB(availableBytes: 900_000_000), 0)
        XCTAssertEqual(AppLocalSummaryProviderProbe.freeDiskGB(availableBytes: 7_500_000_000), 7)
    }

    func testDisposableProbeCannotObserveHostEvenWithInjectedValues() async {
        let probe = AppLocalSummaryProviderProbe(
            appleOnDeviceAvailable: true, usesTemporaryStore: true, capacity: .init(bytes: 1),
            freeDiskGB: { XCTFail("temporary probe read host disk"); return 1 },
            localOllama: { XCTFail("temporary probe reached provider"); return .running(models: []) })
        let result = await probe.probeLocalSummaryProviders()
        XCTAssertEqual(result.memoryGB, 16)
        XCTAssertEqual(result.freeDiskGB, 100)
        XCTAssertEqual(result.ollama, .unavailable)
        XCTAssertTrue(result.appleOnDeviceAvailable)
    }

    @MainActor
    func testAdvisoryProfileNeverRewritesExplicitOrLegacySelections() async {
        let defaults = makeIsolatedDefaults().defaults
        let gib = AppModelMemoryCapacity.gibibyte
        for bytes in [0, 8 * gib - 1, 8 * gib, 8 * gib + 1, 16 * gib, UInt64.max] {
            let preferences = AppModelMemoryPreferences(defaults: defaults, physicalMemoryBytes: bytes)
            XCTAssertEqual(preferences.recommendedProfile, bytes > 0 && bytes <= 8 * gib ? .lightweight : .balanced)
            XCTAssertEqual(preferences.profile, .balanced)
            XCTAssertNil(defaults.object(forKey: AppModelMemoryPreferences.key))
            XCTAssertNil(defaults.object(forKey: "whisperCompact"))
        }
        defaults.set(false, forKey: "whisperCompact")
        defaults.set("ollama", forKey: "summaryEngine")
        let preferences = AppModelMemoryPreferences(defaults: defaults, physicalMemoryBytes: 8 * gib)
        for value: Any in ["unknown", -1, ["lightweight"]] {
            defaults.set(value, forKey: AppModelMemoryPreferences.key)
            XCTAssertEqual(preferences.profile, .balanced)
            XCTAssertEqual(defaults.object(forKey: "whisperCompact") as? Bool, false)
            XCTAssertEqual(defaults.string(forKey: "summaryEngine"), "ollama")
        }
        preferences.setProfile(.lightweight)
        XCTAssertEqual(AppModelMemoryPreferences(defaults: defaults).profile, .lightweight)
    }

    @MainActor
    func testServiceProviderProbeSharesTheProfileMemoryObservation() async throws {
        let defaults = makeIsolatedDefaults().defaults
        let bytes = 8 * AppModelMemoryCapacity.gibibyte
        let services = try AppServices(
            arguments: ["portavoz-app", "-use-temp-store"],
            defaults: defaults,
            modelMemoryPreferences: AppModelMemoryPreferences(defaults: defaults, physicalMemoryBytes: bytes))
        XCTAssertEqual(services.localSummaryProviderProbe().capacity.bytes, bytes)
        XCTAssertTrue(
            services.localSummaryProviderProbe().usesTemporaryStore,
            "the injected storage policy, not the test process arguments, isolates the probe")
    }

    func testCatalogBoundaryRejectsNeitherUnknownMemoryNorInvalidMinimum() {
        let gib = AppModelMemoryCapacity.gibibyte
        for minimum in [-1, 0, Int.max] {
            XCTAssertFalse(AppModelMemoryCapacity(bytes: 0).isBelowCatalogRAM(minimum))
        }
        XCTAssertFalse(AppModelMemoryCapacity(bytes: 1).isBelowCatalogRAM(-1))
        XCTAssertTrue(AppModelMemoryCapacity(bytes: 8 * gib - 1).isBelowCatalogRAM(8))
        XCTAssertFalse(AppModelMemoryCapacity(bytes: 8 * gib).isBelowCatalogRAM(8))
        XCTAssertFalse(AppModelMemoryCapacity(bytes: UInt64.max).isBelowCatalogRAM(8))
    }
}
