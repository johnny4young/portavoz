import ApplicationKit
import Foundation
import IntelligenceKit
import ModelStoreKit

/// Platform probes stay outside application policy and SwiftUI. Injectable
/// observations exercise the actual profile construction without host services.
struct AppLocalSummaryProviderProbe: LocalSummaryProviderProbing {
    let appleOnDeviceAvailable: Bool
    let usesTemporaryStore: Bool
    let capacity: AppModelMemoryCapacity
    let hasInstalledBuiltInModel: Bool
    let freeDiskGB: @Sendable () -> Int?
    let localOllama: @Sendable () async -> LocalOllamaAvailability

    init(
        appleOnDeviceAvailable: Bool,
        usesTemporaryStore: Bool,
        capacity: AppModelMemoryCapacity = .init(),
        hasInstalledBuiltInModel: Bool = false,
        freeDiskGB: @escaping @Sendable () -> Int? = Self.probeFreeDiskGB,
        localOllama: @escaping @Sendable () async -> LocalOllamaAvailability = Self.probeOllama
    ) {
        self.appleOnDeviceAvailable = appleOnDeviceAvailable
        self.usesTemporaryStore = usesTemporaryStore
        self.capacity = capacity
        self.hasInstalledBuiltInModel = hasInstalledBuiltInModel
        self.freeDiskGB = freeDiskGB
        self.localOllama = localOllama
    }

    func probeLocalSummaryProviders() async -> LocalSummaryProviderProfile {
        // Automation must not inherit the host's models, RAM or disk pressure.
        if usesTemporaryStore {
            let automationMemoryGB = AppModelMemoryCapacity.disposableAutomation.wholeGiB
            return LocalSummaryProviderProfile(
                memoryGB: automationMemoryGB,
                freeDiskGB: 100,
                requiredBuiltInDiskGB: Self.requiredBuiltInDiskGB(
                    memoryGB: automationMemoryGB,
                    hasInstalledModel: hasInstalledBuiltInModel),
                appleOnDeviceAvailable: appleOnDeviceAvailable,
                ollama: .unavailable)
        }
        return LocalSummaryProviderProfile(
            memoryGB: capacity.wholeGiB,
            freeDiskGB: freeDiskGB(),
            requiredBuiltInDiskGB: Self.requiredBuiltInDiskGB(
                memoryGB: capacity.wholeGiB,
                hasInstalledModel: hasInstalledBuiltInModel),
            appleOnDeviceAvailable: appleOnDeviceAvailable,
            ollama: await localOllama())
    }

    static func requiredBuiltInDiskGB(memoryGB: Int, hasInstalledModel: Bool) -> Int {
        guard !hasInstalledModel else { return 0 }
        let recommended = ModelCatalog.recommendedMLXSummaryProfile(physicalMemoryGB: memoryGB)
        let bytesPerGB = 1_000_000_000
        let roundedUpGB = (recommended.totalSizeBytes + bytesPerGB - 1) / bytesPerGB
        // Add 1 GB headroom for atomic staging and tokenizer files.
        return max(4, roundedUpGB + 1)
    }

    private static func probeFreeDiskGB() -> Int? {
        freeDiskGB(availableBytes: try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage)
    }

    /// Foundation reports 0 for volumes that cannot answer, so 0 is unknown.
    static func freeDiskGB(availableBytes: Int64?) -> Int? {
        guard let availableBytes, availableBytes > 0 else { return nil }
        return Int(availableBytes / 1_000_000_000)
    }

    private static func probeOllama() async -> LocalOllamaAvailability {
        guard await OllamaService.isRunning() else { return .unavailable }
        return .running(models: await OllamaService.models().map {
            LocalSummaryModel(name: $0.name, parameterSize: $0.parameterSize, bytes: $0.bytes)
        })
    }
}
