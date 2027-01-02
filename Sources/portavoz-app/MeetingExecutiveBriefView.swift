import ApplicationKit
import PortavozCore
import PortavozDesignKit
import SwiftUI

enum MeetingGeneratedDocumentCopyFormat {
    case plainText
    case markdown
    case slack
    case notion
    case email
}

struct MeetingGeneratedDocumentAlternateEngine {
    let engine: SummaryEngine
    let label: String
}

/// Scannable Executive Brief digest rendered directly under the standfirst on
/// the Summary tab so decisions and open to-dos (with owner and due chips) are
/// immediately visible without clicking into sub-tabs.
struct MeetingExecutiveBriefView: View {
    let values: MeetingGeneratedDocumentValues
    let sections: [MeetingGeneratedDocumentPresentation.Section]
    let selectTab: @MainActor (Int) -> Void
    let onToggleActionItem: @MainActor (ActionItem, Bool) -> Void
    let todosTab: Int

    var body: some View {
        let items = values.summary.draft.actionItems
        let shownSections = Array(sections.prefix(3))
        let hiddenSections = max(0, sections.count - shownSections.count)
        if !sections.isEmpty || !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(shownSections.enumerated()), id: \.offset) { index, section in
                    sectionBlock(section, index: index)
                }
                if hiddenSections > 0 {
                    Button {
                        selectTab(shownSections.count + 1)
                    } label: {
                        Text(L10n.format("+%d more sections", hiddenSections))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(PVDesign.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("summary-brief-more-sections")
                }
                if !items.isEmpty {
                    todosBlock(items)
                }
            }
            .padding(.top, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail-executive-brief")
        }
    }

    @ViewBuilder
    private func sectionBlock(
        _ section: MeetingGeneratedDocumentPresentation.Section,
        index: Int
    ) -> some View {
        let previewBullets = section.bulletLines.prefix(3).map(plainBriefBullet)
        if !previewBullets.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    selectTab(index + 1)
                } label: {
                    HStack(spacing: 4) {
                        Text(section.heading)
                            .textCase(.uppercase)
                            .font(.caption2.weight(.semibold))
                            .tracking(0.6)
                            .foregroundStyle(PVDesign.ink3)
                        Text(verbatim: "· \(section.bulletCount)")
                            .font(.caption2)
                            .foregroundStyle(PVDesign.ink3)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(section.heading), \(section.bulletCount)")
                .accessibilityIdentifier("summary-brief-section-\(index + 1)")
                ForEach(Array(previewBullets.enumerated()), id: \.offset) { _, bullet in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "•")
                            .font(.caption)
                            .foregroundStyle(PVDesign.ink3)
                            .accessibilityHidden(true)
                        Text(bullet)
                            .font(.callout)
                            .foregroundStyle(PVDesign.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                let hiddenBullets = max(0, section.bulletCount - previewBullets.count)
                if hiddenBullets > 0 {
                    Button {
                        selectTab(index + 1)
                    } label: {
                        Text(L10n.format("+%d more", hiddenBullets))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(PVDesign.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 12)
                    .accessibilityIdentifier("summary-brief-section-\(index + 1)-more")
                }
            }
        }
    }

    private func todosBlock(_ items: [ActionItem]) -> some View {
        let doneCount = items.filter(\.isDone).count
        let shownItems = Array(items.prefix(4))
        let hiddenItems = max(0, items.count - shownItems.count)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                selectTab(todosTab)
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.text("To-dos"))
                        .textCase(.uppercase)
                        .font(.caption2.weight(.semibold))
                        .tracking(0.6)
                        .foregroundStyle(PVDesign.ink3)
                    Text(verbatim: "· \(doneCount)/\(items.count)")
                        .font(.caption2)
                        .foregroundStyle(PVDesign.ink3)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.format("To-dos · %d/%d", doneCount, items.count))
            .accessibilityIdentifier("summary-brief-todos")
            ForEach(shownItems) { item in
                briefActionRow(item)
            }
            if hiddenItems > 0 {
                Button {
                    selectTab(todosTab)
                } label: {
                    Text(L10n.format("+%d more", hiddenItems))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(PVDesign.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 18)
                .accessibilityIdentifier("summary-brief-todos-more")
            }
        }
    }

    private func briefActionRow(_ item: ActionItem) -> some View {
        let owner = values.speakerDisplayName(for: item.ownerSpeakerID) ?? item.ownerHint
        let due = values.dueLabel(for: item)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { item.isDone },
                    set: { onToggleActionItem(item, $0) }
                )) {
                    EmptyView()
                }
                .toggleStyle(.pvCheckbox)
                .labelsHidden()
                .accessibilityLabel(Text(item.text))
                .accessibilityIdentifier("summary-brief-todo-toggle-\(item.id.uuidString)")
                Text(item.text)
                    .font(.callout)
                    .strikethrough(item.isDone)
                    .foregroundStyle(item.isDone ? PVDesign.ink3 : PVDesign.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if (owner != nil && !(owner?.isEmpty ?? true)) || due != nil {
                FlowLayout(spacing: 6, rowSpacing: 4) {
                    if let owner, !owner.isEmpty {
                        Text(owner)
                            .lineLimit(1)
                            .pvNeutralChip()
                    }
                    if let due {
                        Label(due, systemImage: PVSymbol.today)
                            .lineLimit(1)
                            .pvNeutralChip()
                            .help(item.deadlineText ?? due)
                    }
                }
                .padding(.leading, 22)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func plainBriefBullet(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["- ", "* ", "▸ ", "• ", "· "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
