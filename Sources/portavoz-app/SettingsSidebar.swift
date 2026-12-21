import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Readable, semantically selected destinations and one route to privacy receipts.
struct SettingsSidebar: View {
    private enum Focus: Hashable {
        case search
        case list
        case category(SettingsCategory)
    }

    @Binding var category: SettingsCategory?
    @Binding var query: String
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = AppLanguage.system.rawValue
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var focusedField: Focus?

    private var language: AppLanguage { .fromStorage(appLanguageRaw) }

    private var filtered: [SettingsCategory] {
        SettingsCategory.allCases.filter { $0.matches(query, language: language) }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        if filtered.isEmpty {
                            Text("No matching settings")
                                .font(.callout)
                                .foregroundStyle(PVDesign.ink2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .accessibilityIdentifier("settings-search-empty")
                        } else {
                            ForEach(filtered) { item in
                                navRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                }
                .accessibilityIdentifier("settings-category-list")
                // Edit focus works without Keyboard navigation, unlike plain buttons.
                .focusable(interactions: .edit)
                .focused($focusedField, equals: .list)
                .focusEffectDisabled(focusedField == .list)
                .onMoveCommand { direction in
                    handleMoveCommand(direction, scrollProxy: proxy)
                }
            }
            Spacer(minLength: 0)
        }
        .background { PVDesign.paperSunk.ignoresSafeArea() }
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let border = colorSchemeContrast == .increased ? PVDesign.ink3 : PVDesign.line2
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(PVDesign.ink3)
                .accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(PVDesign.ink)
                .focused($focusedField, equals: .search)
                .accessibilityIdentifier("settings-search-field")
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.held.isEmpty, let first = filtered.first else { return .ignored }
                    category = first
                    focusedField = .list
                    return .handled
                }
                .onKeyPress(.escape, phases: .down) { press in
                    guard press.modifiers.held.isEmpty, !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    focusedField = .search
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(PVDesign.ink2)
                        .frame(minWidth: 18, minHeight: 18)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("settings-search-clear")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(PVDesign.card, in: shape)
        .overlay { shape.strokeBorder(border, lineWidth: 1) }
        .padding(.horizontal, 10)
        .padding(.top, 10)
    }

    private func navRow(_ item: SettingsCategory) -> some View {
        let on = category == item
        let shape = RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
        let selectionAlpha = colorSchemeContrast == .increased ? PVDesign.chipTintIncreased : PVDesign.chipTint
        let selectionBorder = colorSchemeContrast == .increased ? PVDesign.ink : PVDesign.line2
        return Button {
            category = item
            focusedField = .list
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.icon)
                    .font(.system(size: 13))
                    .foregroundStyle(on ? PVDesign.ink : PVDesign.ink2)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(L10n.text(item.titleKey, language: language))
                    .font(.body.weight(on ? .semibold : .regular))
                    .foregroundStyle(PVDesign.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(on ? PVDesign.accent.opacity(selectionAlpha) : .clear, in: shape)
            .overlay {
                if on {
                    let width: CGFloat = colorSchemeContrast == .increased ? 1.5 : 1
                    shape.strokeBorder(selectionBorder, lineWidth: width)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, shape)
        .focused($focusedField, equals: .category(item))
        .id(item)
        .accessibilityLabel(Text(L10n.text(item.titleKey, language: language)))
        .accessibilityHint(Text(L10n.text(item.subtitleKey, language: language)))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("settings-category-\(item.rawValue)")
    }

    private func handleMoveCommand(_ direction: MoveCommandDirection, scrollProxy: ScrollViewProxy) {
        let delta: Int
        switch direction {
        case .down: delta = 1
        case .up: delta = -1
        default: return
        }
        guard !filtered.isEmpty else { return }
        let anchor: SettingsCategory? = if case let .category(focused) = focusedField {
            focused
        } else {
            category
        }
        let target: SettingsCategory
        if let anchor, let idx = filtered.firstIndex(of: anchor) {
            let nextIdx = max(0, min(filtered.count - 1, idx + delta))
            target = filtered[nextIdx]
        } else {
            target = delta > 0 ? filtered[0] : filtered[filtered.count - 1]
        }
        category = target
        if case .category = focusedField { focusedField = .category(target) }
        scrollProxy.scrollTo(target, anchor: .center)
    }
}

extension EventModifiers {
    /// Modifiers the user is holding: Caps Lock and the keypad flag are state, not intent.
    var held: EventModifiers { subtracting([.capsLock, .numericPad]) }
}
