#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import SwiftUI

/// One colour token with its light and dark values (sRGB hex). The hex
/// stays readable so tests can check contrast on the exact values drawn.
/// `increased` replaces both values under Increase Contrast.
public struct PVTone: Sendable {
    public let light: UInt32
    public let dark: UInt32
    public var increased: (light: UInt32, dark: UInt32)?

    public init(_ light: UInt32, _ dark: UInt32, increased: (light: UInt32, dark: UInt32)? = nil) {
        self.light = light
        self.dark = dark
        self.increased = increased
    }

    public init(_ both: UInt32) { self.init(both, both) }

    public func hex(dark isDark: Bool, increasedContrast: Bool = false) -> UInt32 {
        if increasedContrast, let increased { return isDark ? increased.dark : increased.light }
        return isDark ? dark : light
    }

    #if canImport(AppKit)
    public var nsColor: NSColor { nsColor(alpha: 1) }

    private static let appearances: [NSAppearance.Name] = [
        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua
    ]

    public func nsColor(alpha: CGFloat, increasedAlpha: CGFloat? = nil) -> NSColor {
        let highContrastAlpha = increasedAlpha ?? alpha
        let light = PVTone.srgb(hex(dark: false), alpha: alpha)
        let dark = PVTone.srgb(hex(dark: true), alpha: alpha)
        let increasedLight = PVTone.srgb(
            hex(dark: false, increasedContrast: true),
            alpha: highContrastAlpha)
        let increasedDark = PVTone.srgb(
            hex(dark: true, increasedContrast: true),
            alpha: highContrastAlpha)
        return NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: PVTone.appearances) {
            case .accessibilityHighContrastAqua: increasedLight
            case .accessibilityHighContrastDarkAqua: increasedDark
            case .darkAqua: dark
            default: light
            }
        }
    }

    public var color: Color { Color(nsColor: nsColor) }

    public func color(alpha: CGFloat, increasedAlpha: CGFloat? = nil) -> Color {
        Color(nsColor: nsColor(alpha: alpha, increasedAlpha: increasedAlpha))
    }

    public static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }
    #elseif canImport(UIKit)
    public var uiColor: UIColor { uiColor(alpha: 1) }

    public func uiColor(alpha: CGFloat, increasedAlpha: CGFloat? = nil) -> UIColor {
        let highContrastAlpha = increasedAlpha ?? alpha
        let light = PVTone.srgbUIColor(hex(dark: false), alpha: alpha)
        let dark = PVTone.srgbUIColor(hex(dark: true), alpha: alpha)
        let increasedLight = PVTone.srgbUIColor(
            hex(dark: false, increasedContrast: true),
            alpha: highContrastAlpha)
        let increasedDark = PVTone.srgbUIColor(
            hex(dark: true, increasedContrast: true),
            alpha: highContrastAlpha)
        return UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            switch (isDark, isHighContrast) {
            case (false, true): return increasedLight
            case (true, true): return increasedDark
            case (true, false): return dark
            case (false, false): return light
            }
        }
    }

    public var color: Color { Color(uiColor: uiColor) }

    public func color(alpha: CGFloat, increasedAlpha: CGFloat? = nil) -> Color {
        Color(uiColor: uiColor(alpha: alpha, increasedAlpha: increasedAlpha))
    }

    public static func srgbUIColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }
    #endif

    public static func srgbColor(_ hex: UInt32, alpha: CGFloat = 1) -> Color {
        #if canImport(AppKit)
        Color(nsColor: srgb(hex, alpha: alpha))
        #elseif canImport(UIKit)
        Color(uiColor: srgbUIColor(hex, alpha: alpha))
        #endif
    }
}

/// The design system's tokens in Swift, mirroring
/// `docs/design/ds/tokens/colors.css`: ink on paper. Chrome carries no hue;
/// colour belongs to voices, red to the present, amber to you and green to
/// what Portavoz generates.
public enum PVDesign {
    public enum Tone {
        public static let paper = PVTone(0xFBF7F2, 0x121615)
        public static let paperSunk = PVTone(0xF4ECE3, 0x0E1211)
        public static let card = PVTone(0xFFFDFA, 0x191E1C)
        public static let raise = PVTone(0xFFFFFF, 0x222826)
        public static let ink = PVTone(0x14201E, 0xEEEBE2)
        public static let ink2 = PVTone(0x46534F, 0xB4BBB6)
        public static let ink3 = PVTone(0x5C6763, 0x8D9692, increased: (0x46534F, 0xB4BBB6))
        public static let onInk = PVTone(0xFBF7F2, 0x121615)
        public static let now = PVTone(0xB93A22, 0xFF6A4C)
        public static let nowBg = PVTone(0xFBE3DB, 0x3B1710)
        public static let onNow = PVTone(0xFFFFFF, 0x220C05)
        public static let green = PVTone(0x1F6F5C, 0x7FD1B9, increased: (0x145243, 0x9BE0CC))
        public static let greenBg = PVTone(0xE0EEE8, 0x15312B)
        public static let ok = PVTone(0x1F6F5C, 0x6FCF97, increased: (0x145243, 0x9BE0CC))
        public static let you = PVTone(0xF2B33D)
        public static let youInk = PVTone(0x8A5600, 0xF2B33D, increased: (0x6E4300, 0xF7C96B))
        public static let youBg = PVTone(0xFCEBC2, 0x3A2C0C)
        public static let onYou = PVTone(0x14201E)
        /// Native switch, checkbox and slider fills: the dark ink would sit
        /// under the system's white knob, so dark uses ink 3.
        public static let control = PVTone(ink.light, ink3.dark)
    }

    // MARK: Surfaces

    public static let paper = Tone.paper.color
    /// Sidebars and sunk wells.
    public static let paperSunk = Tone.paperSunk.color
    public static let card = Tone.card.color
    public static let raise = Tone.raise.color

    // MARK: Ink

    public static let ink = Tone.ink.color
    public static let ink2 = Tone.ink2.color
    public static let ink3 = Tone.ink3.color
    /// Text and glyphs on an ink fill.
    public static let onInk = Tone.onInk.color
    /// Primary buttons, selection and focus. Reads the ink, never
    /// `PVDesign.accent`; macOS still paints native list selection and
    /// focus rings with the user's system accent.
    public static let accent = ink
    /// The root `.tint`: native controls draw a white knob or tick on it.
    public static let controlTint = Tone.control.color

    // MARK: Meaning

    /// The present only: Record, Stop, the live edge and the now line.
    public static let now = Tone.now.color
    /// Today's well on Radar's due-date board.
    public static let nowBg = Tone.nowBg.color
    /// Labels on a red fill: Stop and the "Now" pill.
    public static let onNow = Tone.onNow.color
    /// Portavoz speaking: briefs, summaries, suggestions, answers.
    public static let green = Tone.green.color
    public static let greenBg = Tone.greenBg.color
    /// Done, ready, connected: reach it through `PVStatus`.
    public static let ok = Tone.ok.color
    /// Warnings and errors carry no hue: ink plus a glyph.
    public static let caution = ink

    // MARK: You

    public static let you = Tone.you.color
    /// Amber as text on paper.
    public static let youInk = Tone.youInk.color
    public static let youBg = Tone.youBg.color
    /// Text on an amber fill.
    public static let onYou = Tone.onYou.color

    // MARK: Lines

    /// Hairlines, tracks and neutral chip fills.
    public static let line = Tone.ink.color(alpha: 0.10, increasedAlpha: 0.20)
    public static let divider = Tone.ink.color(alpha: 0.14, increasedAlpha: 0.44)
    public static let line2 = Tone.ink.color(alpha: 0.22, increasedAlpha: line2IncreasedAlpha)
    /// Keeps control borders at 3:1 non-text contrast under Increase Contrast.
    public static let line2IncreasedAlpha = 0.50

    // MARK: Spacing (12/16/24 core scale)

    public static let space1: CGFloat = 4
    public static let space2: CGFloat = 8
    public static let space3: CGFloat = 12   // tile padding, sidebar gutters
    public static let space4: CGFloat = 16   // card padding, detail padding
    public static let space6: CGFloat = 24   // page padding

    // MARK: Radii (8 insets · 10 tiles · 12 cards · 14 panels · capsules)

    public static let radiusSmall: CGFloat = 8
    public static let radiusTile: CGFloat = 10
    public static let radiusCard: CGFloat = 12
    public static let radiusPanel: CGFloat = 14

    // MARK: Ink tints

    public static let chipTint = 0.14        // selected row, chip capsule
    public static let chipTintIncreased = 0.22 // selected row under Increase Contrast
    public static let offerTint = 0.08       // secondary offer capsule

    // MARK: Offer chips

    /// Ink 2: ink 3 on the offer tint over sunk paper is just under 4.5:1.
    public static let chipOfferInk = ink2
    public static let chipOfferAlpha = 0.07
    public static let chipOfferBg = Tone.ink.color(alpha: chipOfferAlpha)
}

/// What a state looks like on every screen: done is green, needing attention
/// is ink with a warning or error glyph, work under way is ink and idle is
/// ink 3. Domain states name theirs once (`PVStatus+Domains.swift`).
public struct PVStatus: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case done, attention, active, quiet

        public var tint: Color {
            switch self {
            case .done: PVDesign.ok
            case .attention: PVDesign.caution
            case .active: PVDesign.accent
            case .quiet: PVDesign.ink3
            }
        }
    }

    public let tone: Tone
    public let symbol: String

    public init(tone: Tone, symbol: String) {
        self.tone = tone
        self.symbol = symbol
    }

    public var tint: Color { tone.tint }

    public static let success = PVStatus(tone: .done, symbol: PVSymbol.success)
    public static let warning = PVStatus(tone: .attention, symbol: PVSymbol.warning)
    public static let error = PVStatus(tone: .attention, symbol: PVSymbol.error)
    public static let working = PVStatus(tone: .active, symbol: PVSymbol.retry)

    public static func done(_ symbol: String) -> PVStatus { PVStatus(tone: .done, symbol: symbol) }
    public static func attention(_ symbol: String) -> PVStatus { PVStatus(tone: .attention, symbol: symbol) }
    public static func active(_ symbol: String) -> PVStatus { PVStatus(tone: .active, symbol: symbol) }
    public static func quiet(_ symbol: String) -> PVStatus { PVStatus(tone: .quiet, symbol: symbol) }
}

/// A state's title beside its glyph, both in its tint.
public struct PVStatusLabel: View {
    public let title: Text
    public let status: PVStatus

    public init(_ titleKey: LocalizedStringKey, status: PVStatus) {
        title = Text(titleKey)
        self.status = status
    }

    @_disfavoredOverload
    public init(_ title: String, status: PVStatus) {
        self.title = Text(verbatim: title)
        self.status = status
    }

    public var body: some View {
        Label { title } icon: { Image(systemName: status.symbol) }
            .foregroundStyle(status.tint)
    }
}

/// A state's glyph in its tint.
public struct PVStatusIcon: View {
    public let status: PVStatus

    public init(_ status: PVStatus) {
        self.status = status
    }

    public var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(status.tint)
            .accessibilityHidden(true)
    }
}

/// «The colour is the voice»: you are always amber; up to five named
/// voices hold a hue and everyone else is grey (`VoiceCast` decides who).
/// Chrome stays ink so voice is the only colour with meaning.
public enum VoicePalette {
    /// Cobalt, Madder, Moss, Clay, Lagoon.
    public static let hues: [PVTone] = [
        PVTone(0x3B6BD6, 0x7DA1F6),
        PVTone(0xC9437B, 0xEE7DAD),
        PVTone(0x6C8A28, 0xA8C759),
        PVTone(0xB25F36, 0xE09468),
        PVTone(0x2B8FA6, 0x5CC4D6)
    ]
    /// Unnamed voices, voices past the cast, and the far channel of the waveform.
    public static let unnamedTone = PVTone(0x8791A0, 0x99A4B2)

    private static let lightColors = hues.map { PVTone.srgbColor($0.light) }
    private static let darkColors = hues.map { PVTone.srgbColor($0.dark) }

    public static let me = PVDesign.you
    public static let unnamed = unnamedTone.color

    public static func hue(at index: Int, colorScheme: ColorScheme) -> Color {
        let colors = colorScheme == .dark ? darkColors : lightColors
        return colors[((index % colors.count) + colors.count) % colors.count]
    }
}

/// Secondary text: ink 3, never a system grey. It keeps the system's
/// adaptive secondary on an emphasized selection and dims when disabled.
public struct PVInk3Style: ShapeStyle {
    public init() {}

    public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if environment.backgroundProminence == .increased { return AnyShapeStyle(.secondary) }
        return AnyShapeStyle(PVDesign.ink3.opacity(environment.isEnabled ? 1 : 0.5))
    }
}

public extension ShapeStyle where Self == PVInk3Style {
    static var ink3: PVInk3Style { PVInk3Style() }
}

public extension View {
    /// Warning and error copy: ink, set apart by weight rather than hue.
    func cautionText() -> some View {
        foregroundStyle(PVDesign.caution).fontWeight(.semibold)
    }
}

/// One SF Symbol per concept (D536). Views name the concept, never the glyph,
/// so a symbol cannot drift between screens and `sparkles` stays reserved for
/// the ✦ chip that marks generated content (`ChipLabel`). Outlined symbols at
/// regular weight stand in for the design's 1.5 pt round-cap glyphs.
public enum PVSymbol {
    // Navigation
    public static let today = "calendar"
    public static let ask = "text.bubble"
    public static let insights = "chart.bar.xaxis"
    public static let radar = "scope"
    // Assistants and generated work
    public static let apuntador = "questionmark.bubble.fill"
    public static let generate = "wand.and.stars"
    public static let proactive = "bell.badge"
    public static let automations = "bolt.badge.checkmark"
    public static let intelligence = "brain.head.profile"
    // Trust and state
    public static let privacy = "lock.shield"
    public static let success = "checkmark.circle.fill"
    public static let warning = "exclamationmark.circle"
    public static let error = "exclamationmark.triangle.fill"
    public static let retry = "arrow.clockwise"
    public static let correction = "pencil.line"
    public static let translate = "translate"
    public static let history = "clock.arrow.circlepath"
    public static let commitment = "flag"
    public static let person = "person.crop.circle.badge.checkmark"
    // Recording
    public static let record = "record.circle"
    public static let stop = "stop.fill"
}
