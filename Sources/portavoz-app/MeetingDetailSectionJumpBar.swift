import PortavozDesignKit
import SwiftUI

/// Quick jumps to Summary, Transcript or Notes, pinned above the page scroll
/// so the next jump is always at hand.
struct MeetingDetailSectionJumpBar: View {
    let transcriptCount: Int
    let scrollProxy: ScrollViewProxy
    let onSelectNotes: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            jumpButton(L10n.text("Summary"), id: "detail-jump-summary") {
                scrollProxy.pvScrollTo("detail-anchor-summary", anchor: .top, reduceMotion: reduceMotion)
            }
            jumpButton(
                transcriptCount > 0 ? L10n.format("Transcript · %d", transcriptCount) : L10n.text("Transcript"),
                id: "detail-jump-transcript"
            ) {
                scrollProxy.pvScrollTo("detail-anchor-transcript", anchor: .top, reduceMotion: reduceMotion)
            }
            jumpButton(L10n.text("Notes"), id: "detail-jump-notes") {
                onSelectNotes()
                scrollProxy.pvScrollTo("detail-anchor-notes", anchor: .top, reduceMotion: reduceMotion)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-section-jump-bar")
        .padding(.vertical, 8)
        .meetingPageColumn()
        .background(PVDesign.paper)
    }

    private func jumpButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.caption.weight(.medium))
                .foregroundStyle(PVDesign.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(PVDesign.line.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
