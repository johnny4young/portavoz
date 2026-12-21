#if canImport(AppKit)
import AppKit
#endif
import CoreText
import Synchronization
import SwiftUI

/// Fraunces, the display serif bundled under `Resources/Fonts/Fraunces`
/// (SIL OFL 1.1). Every lookup falls back to New York, so a missing file
/// changes the look, never the layout contract.
public enum PVFont {
    public static let family = "Fraunces"
    public static let bundledFolder = "Fraunces"
    public static let faces = ["Fraunces[SOFT,WONK,opsz,wght].ttf", "Fraunces-Italic[SOFT,WONK,opsz,wght].ttf"]

    /// Registers the bundled faces for this process; safe to call again.
    @discardableResult
    public static func registerBundledFonts(in bundle: Bundle = .main) -> Bool {
        guard let folder = bundle.url(forResource: bundledFolder, withExtension: nil) else { return false }
        return register(folder: folder)
    }

    /// True only when both faces register; lookups made before then are dropped.
    public static func register(folder: URL) -> Bool {
        let registered = faces.map { register(face: folder.appendingPathComponent($0)) }.allSatisfy { $0 }
        if registered { cache.withLock { $0.removeAll() } }
        return registered
    }

    private static func register(face: URL) -> Bool {
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(face as CFURL, .process, &error) { return true }
        guard let error = error?.takeRetainedValue() else { return false }
        return CFErrorGetCode(error) == CTFontManagerError.alreadyRegistered.rawValue
    }

    /// The face with its variation axes set, or nil when `family` is not registered.
    public static func ctFont(
        size: CGFloat, weight: CGFloat, soft: CGFloat, italic: Bool, family: String = family
    ) -> CTFont? {
        var attributes: [CFString: Any] = [
            kCTFontFamilyNameAttribute: family,
            kCTFontVariationAttribute: [
                Axis.weight: weight,
                Axis.softness: soft,
                // Optical size follows the point size within the font's 9-144 range.
                Axis.opticalSize: min(max(size, 9), 144),
                Axis.wonky: 0
            ]
        ]
        if italic {
            attributes[kCTFontTraitsAttribute] = [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitItalic.rawValue]
        }
        let font = CTFontCreateWithFontDescriptor(
            CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
        guard CTFontCopyFamilyName(font) as String == family else { return nil }
        if italic, !CTFontGetSymbolicTraits(font).contains(.traitItalic) { return nil }
        return font
    }

    /// A display font and, for upright faces, the width of its widest digit.
    public struct Resolved: Sendable {
        public let font: Font
        /// Nil when Fraunces is missing: the New York fallback has tabular digits.
        public let digitCell: CGFloat?

        public init(font: Font, digitCell: CGFloat?) {
            self.font = font
            self.digitCell = digitCell
        }
    }

    public static func resolve(
        size: CGFloat, weight: CGFloat, soft: CGFloat, italic: Bool, family: String = family
    ) -> Resolved {
        let key = Key(family: family, size: size, weight: weight, soft: soft, italic: italic)
        return cache.withLock { cache in
            if let cached = cache[key] { return cached }
            guard let font = ctFont(size: size, weight: weight, soft: soft, italic: italic, family: family) else {
                let fallback = Font.system(size: size, weight: fallbackWeight(weight), design: .serif)
                let resolved = Resolved(font: italic ? fallback.italic() : fallback.monospacedDigit(), digitCell: nil)
                cache[key] = resolved
                return resolved
            }
            let resolved = Resolved(font: Font(font), digitCell: italic ? nil : widestDigit(in: font))
            cache[key] = resolved
            return resolved
        }
    }

    /// Fraunces has proportional figures only (no `tnum`), so ticking time
    /// sets each digit in a cell this wide.
    private static func widestDigit(in font: CTFont) -> CGFloat? {
        var characters = Array("0123456789".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) else { return nil }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        return advances.map(\.width).max().map { ceil($0) }
    }

    public static func fallbackWeight(_ weight: CGFloat) -> Font.Weight {
        switch weight {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }

    /// A position on a recording's time axis (m:ss): SF Mono. Clock-of-day
    /// labels stay SF with monospaced digits.
    public static func timeCode(_ style: Font.TextStyle = .caption, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight)
    }

    /// `text` with its last run reading `time` set as a time code; the rest
    /// keeps the surrounding font. For localized formats that place the time.
    public static func timeCoded(
        _ text: String, time: String?, style: Font.TextStyle = .caption, weight: Font.Weight = .regular
    ) -> AttributedString {
        var result = AttributedString(text)
        if let time, let range = result.range(of: time, options: .backwards) {
            result[range].font = timeCode(style, weight: weight)
        }
        return result
    }

    /// "Sprint Demo · 02:18" with the time set as a time code.
    public static func timeCoded(
        _ prefix: String, at time: String, style: Font.TextStyle = .caption, weight: Font.Weight = .regular
    ) -> AttributedString {
        var code = AttributedString(time)
        code.font = timeCode(style, weight: weight)
        return AttributedString("\(prefix) · ") + code
    }

    private enum Axis {
        static let weight = tag("wght")
        static let softness = tag("SOFT")
        static let opticalSize = tag("opsz")
        static let wonky = tag("WONK")

        private static func tag(_ name: String) -> Int {
            name.utf8.reduce(0) { $0 << 8 | Int($1) }
        }
    }

    private struct Key: Hashable {
        let family: String
        let size: CGFloat
        let weight: CGFloat
        let soft: CGFloat
        let italic: Bool
    }

    private static let cache = Mutex<[Key: Resolved]>([:])
}

/// One display type role from the design system: Fraunces for titles,
/// numerals and words as heard; SF stays on body text and controls.
public struct PVDisplayStyle: Equatable, Sendable {
    public var size: CGFloat
    public var weight: CGFloat
    public var soft: CGFloat
    public var italic: Bool
    /// Letter spacing in em.
    public var tracking: CGFloat
    /// The text style its size scales with under Dynamic Type.
    public var relativeTo: Font.TextStyle

    public init(
        size: CGFloat,
        weight: CGFloat,
        soft: CGFloat = 40,
        italic: Bool = false,
        tracking: CGFloat = -0.012,
        relativeTo: Font.TextStyle
    ) {
        self.size = size
        self.weight = weight
        self.soft = soft
        self.italic = italic
        self.tracking = tracking
        self.relativeTo = relativeTo
    }

    /// The hero countdown.
    public static let countdown = PVDisplayStyle(
        size: 172, weight: 340, soft: 100, tracking: -0.045, relativeTo: .largeTitle)
    /// The countdown's smaller unit, a lighter cut beside the lead.
    public static let countdownTrail = PVDisplayStyle(
        size: 172, weight: 300, soft: 100, tracking: -0.045, relativeTo: .largeTitle)
    /// The countdown where it shares a narrower section with the brief.
    public static let countdownCompact = countdown.sized(120)
    public static let countdownTrailCompact = countdownTrail.sized(120)
    /// Page and meeting titles.
    public static let title = PVDisplayStyle(size: 40, weight: 480, relativeTo: .largeTitle)
    /// The meeting's title beside the recording's clock.
    public static let stageTitle = PVDisplayStyle(size: 30, weight: 460, relativeTo: .title)
    public static let section = PVDisplayStyle(size: 21, weight: 520, relativeTo: .title2)
    public static let sectionCompact = PVDisplayStyle(size: 19, weight: 520, relativeTo: .title3)
    /// The summary lede that opens a meeting page.
    public static let standfirst = PVDisplayStyle(size: 19.5, weight: 400, tracking: 0, relativeTo: .title3)
    /// Words quoted as they were heard.
    public static let heard = PVDisplayStyle(size: 19, weight: 420, italic: true, tracking: 0, relativeTo: .title3)

    /// A running or scheduled time at a size the surrounding layout allows.
    public static func clock(size: CGFloat) -> PVDisplayStyle {
        PVDisplayStyle(size: size, weight: 400, soft: 100, tracking: 0, relativeTo: .title2)
    }

    public func sized(_ size: CGFloat) -> PVDisplayStyle {
        var style = self
        style.size = size
        return style
    }

    public func resolved(size: CGFloat) -> PVFont.Resolved {
        PVFont.resolve(size: size, weight: weight, soft: soft, italic: italic)
    }
}

private struct PVDisplayModifier: ViewModifier {
    let style: PVDisplayStyle
    @ScaledMetric private var size: CGFloat

    init(_ style: PVDisplayStyle) {
        self.style = style
        _size = ScaledMetric(wrappedValue: style.size, relativeTo: style.relativeTo)
    }

    func body(content: Content) -> some View {
        content
            .font(style.resolved(size: size).font)
            .tracking(size * style.tracking)
    }
}

public extension View {
    /// Sets a display role, scaled with Dynamic Type.
    func pvDisplay(_ style: PVDisplayStyle) -> some View {
        modifier(PVDisplayModifier(style))
    }
}

/// Time set in a display role with every digit in an equal cell, so a
/// ticking clock keeps its width and its digits stay put.
public struct DisplayTimeText: View {
    public let text: String
    public let style: PVDisplayStyle
    @ScaledMetric private var size: CGFloat

    public init(_ text: String, style: PVDisplayStyle) {
        self.text = text
        self.style = style
        _size = ScaledMetric(wrappedValue: style.size, relativeTo: style.relativeTo)
    }

    public var body: some View {
        let resolved = style.resolved(size: size)
        if let cell = resolved.digitCell {
            // Spacing stands in for tracking, which would widen a glyph past its cell.
            HStack(spacing: size * style.tracking) {
                ForEach(Array(text.enumerated()), id: \.offset) { _, character in
                    Text(String(character))
                        .frame(width: character.isNumber ? cell : nil)
                }
            }
            .font(resolved.font)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityAddTraits(.isStaticText)
        } else {
            Text(verbatim: text)
                .font(resolved.font)
                .tracking(size * style.tracking)
        }
    }
}

#if canImport(AppKit)
/// AppKit metrics that mirror SwiftUI's system text styles, for layouts that
/// must know a label's width before SwiftUI draws it.
public enum PVTextMetrics {
    public static func font(_ style: NSFont.TextStyle, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
    }

    public static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
    }
}
#endif
