import SwiftUI
import PortavozDesignKit

struct PVSegment<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    let accessibilityIdentifier: String

    var id: Value { value }
}

/// Tabs on a tinted track; the selected segment is raised. Each segment is
/// its own button so feature tests can address it by identifier.
struct PVSegmentedControl<Value: Hashable>: View {
    let segments: [PVSegment<Value>]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                segmentButton(segment)
            }
        }
        .padding(2)
        .background(PVDesign.line, in: RoundedRectangle(cornerRadius: PVDesign.radiusSmall))
        .accessibilityElement(children: .contain)
        .pvArrowKeySelection(segments.map(\.value), selection: selection) { selection = $0 }
    }

    private func segmentButton(_ segment: PVSegment<Value>) -> some View {
        let selected = segment.value == selection
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            selection = segment.value
        } label: {
            Text(segment.title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(selected ? PVDesign.ink : PVDesign.ink2)
                .padding(.horizontal, 11)
                .frame(minHeight: 24)
                .background {
                    if selected { PVRaisedSurface(cornerRadius: 6) }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pvSegmentButton()
        .accessibilityIdentifier(segment.accessibilityIdentifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Where an arrow key moves a row of segments: left and up step back, right
/// and down step on, stopping at either end.
enum PVSegmentStep {
    static func target<Value: Equatable>(
        from current: Value, in values: [Value], direction: MoveCommandDirection, layoutDirection: LayoutDirection
    ) -> Value? {
        guard let index = values.firstIndex(of: current) else { return values.first }
        let offset = switch direction {
        case .up: -1
        case .down: 1
        case .left: layoutDirection == .rightToLeft ? 1 : -1
        case .right: layoutDirection == .rightToLeft ? -1 : 1
        @unknown default: 0
        }
        let next = index + offset
        return offset != 0 && values.indices.contains(next) ? values[next] : nil
    }
}

extension View {
    /// The row is one focus stop, like a native segmented control, and the
    /// arrow keys move its selection. Its buttons opt out with `pvSegmentButton()`.
    func pvArrowKeySelection<Value: Hashable>(
        _ values: @escaping @autoclosure () -> [Value], selection: Value,
        select: @escaping @MainActor (Value) -> Void
    ) -> some View {
        modifier(PVArrowKeySelection(values: values, selection: selection, select: select))
    }

    func pvSegmentButton() -> some View {
        focusable(false)
    }
}

private struct PVArrowKeySelection<Value: Hashable>: ViewModifier {
    /// Read only on a key press, so a render never builds the list.
    let values: () -> [Value]
    let selection: Value
    let select: @MainActor (Value) -> Void
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content
            // Tab reaches the row only under full keyboard access and a click
            // leaves the keyboard where it was, as on a native segmented control.
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous))
            .focusable(interactions: .activate)
            .onMoveCommand { direction in
                guard let next = PVSegmentStep.target(
                    from: selection, in: values(), direction: direction, layoutDirection: layoutDirection)
                else { return }
                select(next)
            }
    }
}
