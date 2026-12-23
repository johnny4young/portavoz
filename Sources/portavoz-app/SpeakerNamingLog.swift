import ApplicationKit
import os
import PortavozCore

/// Sources, counts and skipped stages only, never names or labels (D76).
enum SpeakerNamingLog {
    private static let logger = Logger(subsystem: "app.portavoz.mac", category: "speaker-naming")

    @Sendable static func record(_ report: AutomaticSpeakerNamingReport) {
        let applied = report.applied.map(\.source.rawValue).joined(separator: ",")
        let skips = report.skips.map(describe).joined(separator: ",")
        logger.info(
            "pass applied=[\(applied, privacy: .public)] suggested=\(report.suggestedCount, privacy: .public) skipped=[\(skips, privacy: .public)] nothingToName=\(report.hadNothingToName, privacy: .public)")
    }

    static func resolved(_ source: SpeakerNameSource, undone: Bool) {
        logger.info("\(undone ? "undone" : "kept", privacy: .public) source=\(source.rawValue, privacy: .public)")
    }

    private static func describe(_ skip: AutomaticSpeakerNamingReport.Skip) -> String {
        switch skip {
        case .timedOut(let stage): "timeout:\(stage.rawValue)"
        case .deferred(let stage): "deferred:\(stage.rawValue)"
        case .heldBack(let stage, _): "pressure:\(stage.rawValue)"
        case .failed(let stage): "failed:\(stage.rawValue)"
        case .refused(let stage): "refused:\(stage.rawValue)"
        }
    }
}
