import Foundation

/// The runtime check Tahoe-only features share; `-simulate-sequoia-capabilities` forces Sequoia.
enum MacOSTahoe {
    static func isRunning(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard !arguments.contains(FoundationModelsCapability.simulatedSequoiaArgument) else { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }
}
