import SwiftUI

/// Places the parts of the stage, each tagged with `stagePart(_:)`, from
/// `RecordingStageLayout.frames`. One container for both widths, so crossing
/// the threshold moves the panel and captions instead of rebuilding them.
struct RecordingStageArrangement: Layout {
    enum Part { case voices, strip, captions, divider, panel }

    let sideBySide: Bool
    let assistFraction: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let voicesWidth = RecordingStageLayout.voicesWidth(stageWidth: bounds.width, sideBySide: sideBySide)
        let voicesHeight = subviews.first { $0[PartKey.self] == .voices }?
            .sizeThatFits(ProposedViewSize(width: voicesWidth, height: nil)).height ?? 0
        let frames = RecordingStageLayout.frames(
            size: bounds.size, sideBySide: sideBySide,
            voicesHeight: voicesHeight, assistFraction: assistFraction)
        for subview in subviews {
            let frame: CGRect? = switch subview[PartKey.self] {
            case .voices: frames.voices
            case .strip: frames.strip
            case .captions: frames.captions
            case .divider: frames.divider
            case .panel: frames.panel
            case nil: nil
            }
            let placed = frame ?? .zero
            subview.place(
                at: CGPoint(x: bounds.minX + placed.minX, y: bounds.minY + placed.minY),
                proposal: ProposedViewSize(placed.size))
        }
    }

    fileprivate struct PartKey: LayoutValueKey {
        static let defaultValue: Part? = nil
    }
}

extension View {
    /// Which part of the recording stage this view is.
    func stagePart(_ part: RecordingStageArrangement.Part) -> some View {
        layoutValue(key: RecordingStageArrangement.PartKey.self, value: part)
    }
}
