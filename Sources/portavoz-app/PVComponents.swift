import SwiftUI
import PortavozDesignKit

// The base controls Portavoz shares in shape with Secreteo (D646): 8 pt
// rounded buttons, capsule chips and status pills, outlined and tinted cards.

// MARK: Buttons

/// Ink primary, raised secondary, or the red Stop. Height follows the
/// control size; focus keeps the system ring (D643).
struct PVButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, stop }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        PVButtonBody(kind: kind, configuration: configuration)
    }
}

extension ButtonStyle where Self == PVButtonStyle {
    static var pvPrimary: PVButtonStyle { PVButtonStyle(kind: .primary) }
    static var pvSecondary: PVButtonStyle { PVButtonStyle(kind: .secondary) }
    static var pvStop: PVButtonStyle { PVButtonStyle(kind: .stop) }
}

private struct PVButtonBody: View {
    let kind: PVButtonStyle.Kind
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
        let compact = controlSize == .small || controlSize == .mini
        let (foreground, background) = colors
        let secondaryWidth: CGFloat = colorSchemeContrast == .increased ? 1 : 0.5
        configuration.label
            .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 10 : 13)
            .frame(minHeight: height)
            .background {
                if kind == .secondary {
                    shape.fill(background).overlay { shape.strokeBorder(PVDesign.line2, lineWidth: secondaryWidth) }
                } else {
                    shape.fill(background).shadow(
                        color: .black.opacity(isEnabled && !surfaceAppearance.flattensElevation ? 0.2 : 0),
                        radius: 1,
                        y: 1)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
    }

    private var height: CGFloat {
        switch controlSize {
        case .mini, .small: 24
        case .large: 32
        case .extraLarge: 36
        default: 30
        }
    }

    private var colors: (Color, Color) {
        switch kind {
        case .primary: (PVDesign.onInk, PVDesign.ink)
        case .secondary: (PVDesign.ink, PVDesign.raise)
        case .stop: (PVDesign.onNow, PVDesign.now)
        }
    }
}

struct RecordDot: View {
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(PVDesign.now)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A Record button label: the red dot, then the title.
struct RecordLabel: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        HStack(spacing: 7) {
            RecordDot()
            Text(title)
        }
    }
}

/// An inline text link in ink, never the system blue.
struct PVLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PVLinkButtonBody(configuration: configuration)
    }
}

private struct PVLinkButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundStyle(PVDesign.accent)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(Rectangle())
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

extension ButtonStyle where Self == PVLinkButtonStyle {
    static var pvLink: PVLinkButtonStyle { PVLinkButtonStyle() }
}

// MARK: Pills

private struct PVPillShape: ViewModifier {
    let background: Color
    let trailing: CGFloat

    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.leading, 9)
            .padding(.trailing, trailing)
            .frame(minHeight: 22)
            .background(background, in: Capsule())
    }
}

extension View {
    /// The family chip shape: 22 pt capsule, 11 pt semibold label. A chip
    /// that ends in a small button passes a tighter trailing inset.
    func pvPill(_ background: Color, trailing: CGFloat = 9) -> some View {
        modifier(PVPillShape(background: background, trailing: trailing))
    }
}

extension View {
    /// A neutral chip that states a fact: ink 2 on the offer tint.
    func pvNeutralChip() -> some View {
        foregroundStyle(PVDesign.chipOfferInk).pvPill(PVDesign.chipOfferBg)
    }
}

/// A neutral offer chip that is itself a button.
struct PVOfferChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .pvNeutralChip()
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

extension ButtonStyle where Self == PVOfferChipButtonStyle {
    static var pvOfferChip: PVOfferChipButtonStyle { PVOfferChipButtonStyle() }
}

/// The solid "Now 3:15" playhead label in the colour of the present.
struct StatusPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(PVDesign.onNow)
            .padding(.horizontal, 8)
            .frame(minHeight: 20)
            .background(PVDesign.now, in: Capsule())
    }
}

// MARK: Cards

enum PVCardStyle {
    /// Commitments and other records: card fill, hairline outline; secondary
    /// text uses ink 3.
    case outlined
    /// Text Portavoz generated: green tint, no outline; secondary text uses
    /// ink 2 and tertiary ink 3, both above 4.5:1 on the tint.
    case generated
}

extension View {
    /// A full-width card; the content leads from the top-left corner.
    @ViewBuilder
    func pvCard(_ style: PVCardStyle, padding: CGFloat = PVDesign.space3) -> some View {
        let laidOut = frame(maxWidth: .infinity, alignment: .topLeading).padding(padding)
        switch style {
        case .outlined:
            laidOut.foregroundStyle(PVDesign.ink, PVDesign.ink3, PVDesign.ink3).pvCardSurface()
        case .generated:
            laidOut.foregroundStyle(PVDesign.ink, PVDesign.ink2, PVDesign.ink3)
                .modifier(PVGeneratedCardSurfaceModifier())
        }
    }

    /// The card on paper without layout: card fill and a hairline, for blocks
    /// that set their own padding.
    func pvCardSurface(cornerRadius: CGFloat = PVDesign.radiusTile) -> some View {
        modifier(PVCardSurfaceModifier(cornerRadius: cornerRadius))
    }

    /// A sunk well for text editors and previews inside a sheet or card.
    func pvWell() -> some View {
        modifier(PVWellModifier())
    }
}

/// The small uppercase line that names what a card holds.
struct PVCardCaption: View {
    let text: String
    var systemImage: String?
    let tint: Color

    var body: some View {
        Group {
            if let systemImage {
                Label(text, systemImage: systemImage)
            } else {
                Text(text)
            }
        }
        .font(.caption2.weight(.semibold))
        .tracking(1.2)
        .textCase(.uppercase)
        .foregroundStyle(tint)
    }
}

// MARK: Checkbox

/// A 15 pt rounded box: ink outline, ink fill with a paper tick when on.
struct PVCheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                box(isOn: configuration.isOn)
                configuration.label
            }
            .contentShape(Rectangle())
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }

    private func box(isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        return ZStack {
            if isOn {
                shape.fill(PVDesign.ink)
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(PVDesign.onInk)
            } else {
                shape.strokeBorder(PVDesign.ink2, lineWidth: 1.4)
            }
        }
        .frame(width: 15, height: 15)
        .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
    }
}

extension ToggleStyle where Self == PVCheckboxToggleStyle {
    static var pvCheckbox: PVCheckboxToggleStyle { PVCheckboxToggleStyle() }
}

private struct PVCardSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let stroke = colorSchemeContrast == .increased ? PVDesign.line2 : PVDesign.line
        return content
            .background(PVDesign.card, in: shape)
            .overlay { shape.strokeBorder(stroke, lineWidth: 1) }
    }
}

private struct PVWellModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
        return content
            .background(PVDesign.paperSunk, in: shape)
            .overlay {
                if colorSchemeContrast == .increased {
                    shape.strokeBorder(PVDesign.line2, lineWidth: 1)
                }
            }
    }
}

/// Hairline rule with stronger contrast in Increased Contrast mode.
struct PVDivider: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(PVDesign.divider)
            .frame(
                width: axis == .vertical ? 1 : nil,
                height: axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}

private struct PVGeneratedCardSurfaceModifier: ViewModifier {
    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PVDesign.radiusTile, style: .continuous)
        content
            .background(PVDesign.greenBg, in: shape)
            .overlay {
                if surfaceAppearance.increasesBorderContrast {
                    shape.strokeBorder(surfaceAppearance.hairlineBorderColor, lineWidth: 1)
                }
            }
    }
}

/// The selected-item surface: raised paper, a hairline ring and a soft shadow.
struct PVRaisedSurface: View {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let width: CGFloat = colorSchemeContrast == .increased ? 1 : 0.5
        shape.fill(PVDesign.raise)
            .overlay { shape.strokeBorder(PVDesign.line2, lineWidth: width) }
            .shadow(color: .black.opacity(surfaceAppearance.flattensElevation ? 0 : 0.08), radius: 1, y: 1)
    }
}
