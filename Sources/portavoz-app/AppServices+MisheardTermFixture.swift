import Foundation

extension AppServices {
    /// The cited seed line; `-seed-misheard-term` swaps in a realistic
    /// mishearing for the learned-vocabulary journey.
    static var seedDemoCitedSegmentText: String {
        ProcessInfo.processInfo.arguments.contains("-seed-misheard-term")
            ? "El rollout de porta voz queda para el viernes."
            : "El rollout del modelo queda para el viernes."
    }
}
