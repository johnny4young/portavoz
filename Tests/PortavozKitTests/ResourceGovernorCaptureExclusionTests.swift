import PortavozCore
import XCTest

final class ResourceGovernorCaptureExclusionTests: XCTestCase {
    private let policy = ResourceGovernorPolicy()

    func testUnknownHostEvictsIdleWhisperBeforeMLXLoadDuringCapture() {
        XCTAssertEqual(
            policy.evaluate(
                request: captureRequest(
                    workloadClass: .userInitiated,
                    kind: .languageInference,
                    operation: .load),
                snapshot: captureSnapshot(
                    captureState: .active,
                    memoryTier: .unknown,
                    residentModels: [captureResident(.qualitySpeech)])
            ),
            ResourceGovernorDecision(
                disposition: .admitWithReducedConcurrency,
                evictIdleModels: [.qualitySpeech]))
    }

    func testUnknownHostDefersMLXWhenWhisperIsBusyDuringCapture() {
        XCTAssertEqual(
            policy.evaluate(
                request: captureRequest(
                    workloadClass: .userInitiated,
                    kind: .languageInference,
                    operation: .load),
                snapshot: captureSnapshot(
                    captureState: .active,
                    memoryTier: .unknown,
                    residentModels: [
                        captureResident(.qualitySpeech, isIdle: false)
                    ])
            ),
            ResourceGovernorDecision(
                disposition: .defer(until: .captureStops)))
    }

    func testStandardAndLargeHostsAlsoDeferHeavyPairDuringCapture() {
        for tier in [ResourceMemoryTier.standard, .large] {
            XCTAssertEqual(
                policy.evaluate(
                    request: captureRequest(
                        workloadClass: .userInitiated,
                        kind: .languageInference,
                        operation: .load),
                    snapshot: captureSnapshot(
                        captureState: .active,
                        memoryTier: tier,
                        residentModels: [
                            captureResident(.qualitySpeech, isIdle: false)
                        ])
                ),
                ResourceGovernorDecision(
                    disposition: .defer(until: .captureStops)),
                "Heavy-pair capture protection must hold on \(tier)")
        }
    }

    func testLargeHostDefersHeavyMLXAboveLiveCapDuringCaptureAndAdmitsCompact() {
        let heavyBytes: UInt64 = 20_418_621_150
        let balancedBytes: UInt64 = 5_977_427_298
        let compactBytes: UInt64 = 3_030_000_000

        for bytes in [balancedBytes, heavyBytes] {
            XCTAssertEqual(
                policy.evaluate(
                    request: captureRequest(
                        workloadClass: .liveInteractive,
                        kind: .languageInference,
                        operation: .execute,
                        requestedFootprintBytes: bytes),
                    snapshot: captureSnapshot(
                        captureState: .active,
                        memoryTier: .large,
                        residentModels: [
                            captureResident(.liveSpeech, isIdle: false),
                            captureResident(.speakerDiarization, isIdle: false)
                        ])
                ).disposition,
                .defer(until: .captureStops))
        }

        XCTAssertEqual(
            policy.evaluate(
                request: captureRequest(
                    workloadClass: .liveInteractive,
                    kind: .languageInference,
                    operation: .execute,
                    requestedFootprintBytes: compactBytes),
                snapshot: captureSnapshot(
                    captureState: .active,
                    memoryTier: .large,
                    residentModels: [
                        captureResident(.liveSpeech, isIdle: false),
                        captureResident(.speakerDiarization, isIdle: false)
                    ])
            ).disposition,
            .admitNow)
    }

    func testStartingCaptureEvictsIdleHeavyMLXWithoutQualitySpeechOnLargeHost() {
        let evictions = policy.evaluate(
            request: captureRequest(
                workloadClass: .maintenance,
                kind: .uiProjection,
                operation: .release),
            snapshot: captureSnapshot(
                captureState: .starting,
                memoryTier: .large,
                residentModels: [
                    captureResident(
                        .languageIntelligence,
                        measuredFootprintBytes: 20_418_621_150,
                        isIdle: true)
                ])
        ).evictIdleModels

        XCTAssertEqual(evictions, [.languageIntelligence])
    }

    func testStartingCaptureKeepsCompactIdleMLXWhenNominal() {
        let evictions = policy.evaluate(
            request: captureRequest(
                workloadClass: .maintenance,
                kind: .uiProjection,
                operation: .release),
            snapshot: captureSnapshot(
                captureState: .starting,
                memoryTier: .large,
                residentModels: [
                    captureResident(
                        .languageIntelligence,
                        measuredFootprintBytes: 3_030_000_000,
                        isIdle: true)
                ])
        ).evictIdleModels

        XCTAssertTrue(evictions.isEmpty)
    }

    func testMemoryTierClassificationFromPhysicalBytes() {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 0), .unknown)
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 8 * gib), .constrained)
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 16 * gib), .standard)
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 24 * gib), .standard)
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 32 * gib), .large)
        XCTAssertEqual(ResourceMemoryTier.from(physicalMemoryBytes: 36 * gib), .large)
    }

    func testProtectedCaptureReleaseEvictsIdleHeavyPairOnUnknownHost() {
        XCTAssertEqual(
            policy.evaluate(
                request: captureRequest(
                    workloadClass: .maintenance,
                    kind: .uiProjection,
                    operation: .release),
                snapshot: captureSnapshot(
                    captureState: .starting,
                    memoryTier: .unknown,
                    residentModels: [
                        captureResident(.qualitySpeech),
                        captureResident(.languageIntelligence)
                    ])
            ).evictIdleModels,
            [.qualitySpeech, .languageIntelligence])
    }
}

private func captureRequest(
    workloadClass: ResourceWorkloadClass,
    kind: ResourceWorkloadKind,
    operation: ResourceWorkloadOperation,
    requestedFootprintBytes: UInt64? = nil
) -> ResourceGovernorRequest {
    ResourceGovernorRequest(
        descriptor: ResourceWorkloadDescriptor(
            workloadClass: workloadClass,
            kind: kind,
            operation: operation),
        phase: .admission,
        requestedFootprintBytes: requestedFootprintBytes)
}

private func captureSnapshot(
    captureState: ResourceCaptureState,
    memoryTier: ResourceMemoryTier,
    residentModels: [ResourceResidentModel]
) -> ResourceGovernorSnapshot {
    ResourceGovernorSnapshot(
        capture: ResourceCaptureSnapshot(
            state: captureState,
            sourceHealth: .healthy),
        memoryTier: memoryTier,
        diskState: .sufficient,
        memoryPressure: .nominal,
        thermalState: .nominal,
        residentModels: residentModels,
        hasForegroundAction: false,
        durableBacklog: .empty,
        powerSource: .external,
        isLowPowerModeEnabled: false)
}

private func captureResident(
    _ family: ResourceModelFamily,
    measuredFootprintBytes: UInt64? = nil,
    isIdle: Bool = true
) -> ResourceResidentModel {
    ResourceResidentModel(
        family: family,
        measuredFootprintBytes: measuredFootprintBytes,
        isIdle: isIdle)
}
