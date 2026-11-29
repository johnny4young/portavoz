import SwiftUI

/// When a put-off suggestion comes back for review.
enum CommitmentReviewLater: CaseIterable {
    case tomorrow
    case nextWeek

    var days: Int {
        switch self {
        case .tomorrow: 1
        case .nextWeek: 7
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next week"
        }
    }

    /// Suffix of the item's identifier: `defer-tomorrow`, `defer-week`.
    var identifierSuffix: String {
        switch self {
        case .tomorrow: "defer-tomorrow"
        case .nextWeek: "defer-week"
        }
    }

    func revisitAt() -> Date? {
        Calendar.autoupdatingCurrent.date(byAdding: .day, value: days, to: Date())
    }
}

/// Review later's choices for a suggested commitment, the same on every
/// surface. The compact form folds them, with Dismiss, behind ⋯.
struct CommitmentReviewLaterMenu: View {
    enum Style {
        /// A titled menu beside the surface's own Dismiss button.
        case titled(LocalizedStringKey)
        /// ⋯ holding Review later and Dismiss.
        case more(dismiss: () -> Void)
    }

    let style: Style
    /// Maps `defer`, `defer-tomorrow`, `defer-week` and `dismiss` to the surface's identifiers.
    let identifier: (String) -> String
    let reviewLater: (CommitmentReviewLater) -> Void

    var body: some View {
        switch style {
        case .titled(let title):
            Menu(title) { choices }
                .accessibilityIdentifier(identifier("defer"))
        case .more(let dismiss):
            Menu {
                Menu("Review later") { choices }
                Button("Dismiss", role: .destructive, action: dismiss)
                    .accessibilityIdentifier(identifier("dismiss"))
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(PVDesign.ink3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.text("Review later"))
            .help(L10n.text("Review later"))
            .accessibilityIdentifier(identifier("more"))
        }
    }

    private var choices: some View {
        ForEach(CommitmentReviewLater.allCases, id: \.self) { later in
            Button(later.title) { reviewLater(later) }
                .accessibilityIdentifier(identifier(later.identifierSuffix))
        }
    }
}
