import PortavozCore
import SwiftUI

/// Compact removable capsule chip showing the applied Ask date filter.
struct AskDateFilterChip: View {
    let range: AskDateRange
    let chipIdentifier: String
    let removeIdentifier: String
    let onRemove: () -> Void

    var body: some View {
        let text = AskDateRangePresentation.label(for: range)
        HStack(spacing: 5) {
            Image(systemName: "calendar")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .frame(width: 14, height: 14)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("Remove date filter and search all dates"))
            .accessibilityLabel(L10n.format("Remove date filter: %@", text))
            .accessibilityIdentifier(removeIdentifier)
        }
        .foregroundStyle(PVDesign.ink2)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(PVDesign.line, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(chipIdentifier)
    }
}
