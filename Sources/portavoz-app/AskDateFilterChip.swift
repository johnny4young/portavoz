import PortavozCore
import PortavozDesignKit
import SwiftUI

/// The meeting dates an answer was limited to; pressing it searches them all.
struct AskDateFilterChip: View {
    let range: AskDateRange
    let onRemove: () -> Void

    var body: some View {
        let dates = AskAnswerPresentation.dates(of: range)
        Button(action: onRemove) {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                Text(verbatim: dates).lineLimit(1)
                Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(PVDesign.ink2)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(PVDesign.line, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L10n.text("Search all dates"))
        .accessibilityLabel(L10n.text("Search all dates"))
        .accessibilityValue(dates)
    }
}
