import ApplicationKit
import Foundation
import IntelligenceKit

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

    /// Room for Compact, the smallest built-in model; none once one is installed.
    private var requiredBuiltInDiskGB: Int { hasInstalledBuiltInModel ? 0 : 4 }

    func probeLocalSummaryProviders() async -> LocalSummaryProviderProfile {
        // Automation must not inherit the host's models, RAM or disk pressure.
        if usesTemporaryStore {
            let automationMemoryGB = AppModelMemoryCapacity.disposableAutomation.wholeGiB
            return LocalSummaryProviderProfile(
                memoryGB: automationMemoryGB,
                freeDiskGB: 100,
                requiredBuiltInDiskGB: requiredBuiltInDiskGB,
                appleOnDeviceAvailable: appleOnDeviceAvailable,
                ollama: .unavailable)
        }
        return LocalSummaryProviderProfile(
            memoryGB: capacity.wholeGiB,
            freeDiskGB: freeDiskGB(),
            requiredBuiltInDiskGB: requiredBuiltInDiskGB,
            appleOnDeviceAvailable: appleOnDeviceAvailable,
            ollama: await localOllama())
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
            LocalSummaryModel(
                name: $0.name, parameterSize: $0.parameterSize, bytes: $0.bytes, isRemote: $0.isRemote)
        })
    }
}
