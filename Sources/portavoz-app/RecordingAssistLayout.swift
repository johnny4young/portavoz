import Foundation
import PortavozFeatureKit

/// How the live recording screen divides its flexible height between the
/// captions and the assist area.
///
/// The assist area used to be pinned at `maxHeight: 260` while the captions
/// took every flexible point, so a taller window grew only the captions and
/// eight panels competed inside a box that never moved. One real 18-minute
/// meeting put roughly 1 950 pt of content in it (D504).
enum RecordingAssistLayout {
    /// Neither zone may collapse: the captions are the meeting, and the
    /// assist area is why the window is open at all.
    static let minimumFraction = 0.25
    static let maximumFraction = 0.70
    static let defaultFraction = 0.42
    static let minimumCaptionsHeight: CGFloat = 132
    /// The captions' 42 pt top fade plus one clear caption row: what a short
    /// window keeps before the assist floor gives way.
    static let compactCaptionsHeight: CGFloat = 76
    /// The tabs, the focus card, a usable list and the note field with markers.
    static let minimumAssistHeight: CGFloat = 250
    /// Pointer target for the divider; the visible capsule is thinner.
    static let dividerHeight: CGFloat = 14
    /// One keyboard or VoiceOver step on the divider.
    static let fractionStep = 0.05

    struct Split: Equatable {
        let captions: CGFloat
        let assist: CGFloat
    }

    static func clamp(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return defaultFraction }
        return min(max(fraction, minimumFraction), maximumFraction)
    }

    /// Divides the height left after the recording bar and its banners.
    ///
    /// When the window is too short to honor both floors, the captions give way
    /// to one clear line so the assist area keeps a usable list; shorter still,
    /// they keep their proportional share. Paying one floor in full drove the
    /// other to zero — with several banners stacked on a small window the
    /// captions disappeared and the meeting had no words on screen (D507). Rounding down and clamping
    /// keeps the arithmetic from handing SwiftUI a negative frame in the last
    /// couple of points before the split is degenerate anyway (D508).
    static func split(total: CGFloat, fraction: Double) -> Split {
        guard total.isFinite else { return Split(captions: 0, assist: 0) }
        let usable = max(total - dividerHeight, 0)
        guard usable > 0 else { return Split(captions: 0, assist: 0) }
        guard usable >= minimumCaptionsHeight + minimumAssistHeight else {
            let proportional = usable * minimumCaptionsHeight / (minimumCaptionsHeight + minimumAssistHeight)
            let captions = max(usable - minimumAssistHeight, min(compactCaptionsHeight, proportional))
            let assist = min(max((usable - captions).rounded(.down), 0), usable)
            return Split(captions: usable - assist, assist: assist)
        }
        let requested = (usable * clamp(fraction)).rounded()
        let bounded = min(
            max(requested, minimumAssistHeight),
            usable - minimumCaptionsHeight)
        return Split(captions: usable - bounded, assist: bounded)
    }

    /// The fraction after dragging the divider up by `points` — up grows the
    /// assist area, which is the direction the handle appears to move.
    static func fraction(
        from anchor: Double,
        draggedUpBy points: CGFloat,
        total: CGFloat
    ) -> Double {
        let usable = max(total - dividerHeight, 1)
        return clamp(anchor + Double(points) / Double(usable))
    }
}

/// The assist area keeps four tabs: Apuntador (questions, interview and
/// proactive signals), Summary (rolling live highlights), Objectives, and
/// Notes. The focus slot under the tabs lifts urgent cards (D504).
enum RecordingAssistTab: String, CaseIterable, Identifiable, Sendable {
    case companion
    case summary
    case objectives
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .companion: L10n.text("Apuntador")
        case .summary: L10n.text("Summary")
        case .objectives: L10n.text("Objectives")
        case .notes: L10n.text("Notes")
        }
    }
}

/// What earns the one focus slot above the tabs.
enum RecordingFocusSlot: Equatable, Sendable {
    case none
    case catchUp
    case directedCard(UUID)
    case nextQuestion

    /// What the user just asked for comes first, then what arrived on its own.
    ///
    /// Catch-up and the suggested next question are there because the user
    /// pressed a button seconds ago; a directed card arrives unbidden. Ranking
    /// the directed card higher meant one undismissed card silently swallowed
    /// every later press of "Suggest a question" for the rest of the meeting —
    /// the button did nothing, not even show its spinner. Nothing is lost by
    /// the order: a directed card is also reachable in the Companion tab,
    /// while the other two have this slot as their only home (D508).
    static func resolve(
        hasCatchUp: Bool,
        directedCardID: UUID?,
        hasNextQuestion: Bool
    ) -> RecordingFocusSlot {
        if hasCatchUp { return .catchUp }
        if hasNextQuestion { return .nextQuestion }
        if let directedCardID { return .directedCard(directedCardID) }
        return .none
    }
}

/// When the live voices and the assist panel share a row.
enum RecordingStageLayout {
    /// The board's panel: 322 pt beside a 620 pt table, about a third of the row.
    static let panelWidth: CGFloat = 322
    static let panelShare: CGFloat = 0.34
    static let columnGap: CGFloat = 40
    /// The voices table's narrow metrics with a usable bar.
    static let minimumVoicesWidth: CGFloat = 400
    /// The panel never shrinks below its tabs, a card and the note field.
    static let panelMinimumHeight: CGFloat = 300
    static let horizontalPadding: CGFloat = 20

    static func isSideBySide(width: CGFloat) -> Bool {
        width >= minimumVoicesWidth + columnGap + panelWidth + 2 * horizontalPadding
    }

    static let stripHeight: CGFloat = 72
    static let spacing: CGFloat = 12
    /// Beside the panel the table keeps three rows, about what the panel needs anyway.
    static let minimumSharedRowVoices = 3
    /// The table's caption, its raised lead row and the fold row.
    static let voicesChromeHeight: CGFloat = 22 + 44 + 30

    /// What stays under the table: the strip and the captions, plus the assist area when stacked.
    private static func reservedHeight(sideBySide: Bool) -> CGFloat {
        let floors = sideBySide
            ? RecordingAssistLayout.minimumCaptionsHeight
            : RecordingAssistLayout.minimumCaptionsHeight + RecordingAssistLayout.dividerHeight
                + RecordingAssistLayout.minimumAssistHeight
        return 2 * spacing + stripHeight + floors
    }

    /// What the voices table shows in the height the stage has.
    enum Voices: Equatable {
        /// Up to this many rows under the caption; the rest fold into "Others".
        case rows(Int)
        /// Only the leading voice: stacked, the captions and the assist area come first.
        case leadOnly
    }

    /// A short stage folds voice rows instead of squeezing the captions and the assist area.
    static func voices(height: CGFloat, sideBySide: Bool) -> Voices {
        guard height.isFinite else { return sideBySide ? .rows(minimumSharedRowVoices) : .leadOnly }
        let room = height - reservedHeight(sideBySide: sideBySide) - voicesChromeHeight
        let fitting = 1 + Int((room / LiveVoicesTableMetrics.rowHeight).rounded(.down))
        if sideBySide { return .rows(max(minimumSharedRowVoices, fitting)) }
        return fitting >= 1 ? .rows(fitting) : .leadOnly
    }

    /// The shared row's floor: the panel's, less what a short stage owes the strip and captions.
    static func rowMinimumHeight(height: CGFloat) -> CGFloat {
        guard height.isFinite else { return panelMinimumHeight }
        return min(panelMinimumHeight, max(0, height - reservedHeight(sideBySide: true)))
    }

    /// The panel keeps the board's share of a wide row, never under 322 pt.
    static func panelWidth(for width: CGFloat) -> CGFloat {
        guard width.isFinite else { return panelWidth }
        return max(panelWidth, ((width - 2 * horizontalPadding) * panelShare).rounded())
    }

    /// Where each part of the stage sits. The divider exists only when stacked.
    struct Frames: Equatable {
        var voices: CGRect
        var strip: CGRect
        var captions: CGRect
        var divider: CGRect?
        var panel: CGRect
    }

    /// The voices width the table is measured at, beside the panel or across the stage.
    static func voicesWidth(stageWidth: CGFloat, sideBySide: Bool) -> CGFloat {
        let inner = max(0, stageWidth - 2 * horizontalPadding)
        guard sideBySide else { return inner }
        return max(0, inner - columnGap - panelWidth(for: stageWidth))
    }

    /// The height the stacked captions, divider and panel share under the strip.
    static func assistSplitTotal(stageHeight: CGFloat, voicesHeight: CGFloat) -> CGFloat {
        max(0, stageHeight - voicesHeight - stripHeight - 2 * spacing)
    }

    /// Every frame stays inside the stage: a stage shorter than its content
    /// squeezes the lowest parts to zero instead of drawing over the footer.
    static func frames(
        size: CGSize, sideBySide: Bool, voicesHeight: CGFloat, assistFraction: Double
    ) -> Frames {
        let raw = unclampedFrames(
            size: size, sideBySide: sideBySide, voicesHeight: voicesHeight, assistFraction: assistFraction)
        let clamp = { (frame: CGRect) -> CGRect in
            let top = min(max(frame.minY, 0), size.height)
            return CGRect(x: frame.minX, y: top, width: frame.width, height: max(0, min(frame.maxY, size.height) - top))
        }
        return Frames(
            voices: clamp(raw.voices), strip: clamp(raw.strip), captions: clamp(raw.captions),
            divider: raw.divider.map(clamp), panel: clamp(raw.panel))
    }

    private static func unclampedFrames(
        size: CGSize, sideBySide: Bool, voicesHeight: CGFloat, assistFraction: Double
    ) -> Frames {
        let left = horizontalPadding
        let inner = max(0, size.width - 2 * horizontalPadding)
        let voicesWidth = voicesWidth(stageWidth: size.width, sideBySide: sideBySide)
        let voices = CGRect(x: left, y: 0, width: voicesWidth, height: voicesHeight)
        if sideBySide {
            let panelWidth = panelWidth(for: size.width)
            let row = max(voicesHeight, rowMinimumHeight(height: size.height))
            let strip = CGRect(x: left, y: row + spacing, width: inner, height: stripHeight)
            let captionsTop = strip.maxY + spacing
            return Frames(
                voices: voices,
                strip: strip,
                captions: CGRect(x: left, y: captionsTop, width: inner, height: max(0, size.height - captionsTop)),
                divider: nil,
                panel: CGRect(x: left + inner - panelWidth, y: 0, width: panelWidth, height: row))
        }
        let strip = CGRect(x: left, y: voicesHeight + spacing, width: inner, height: stripHeight)
        let split = RecordingAssistLayout.split(
            total: assistSplitTotal(stageHeight: size.height, voicesHeight: voicesHeight),
            fraction: assistFraction)
        let captions = CGRect(x: left, y: strip.maxY + spacing, width: inner, height: split.captions)
        let divider = CGRect(
            x: 0, y: captions.maxY, width: size.width, height: RecordingAssistLayout.dividerHeight)
        return Frames(
            voices: voices,
            strip: strip,
            captions: captions,
            divider: divider,
            panel: CGRect(x: left, y: divider.maxY, width: inner, height: split.assist))
    }
}
