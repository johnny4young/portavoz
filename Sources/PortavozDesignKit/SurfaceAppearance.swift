import Foundation
import SwiftUI

/// Per-app window, panel, and floating control surface preference.
public enum SurfaceAppearance: String, Sendable {
    case system
    case solid

    public static let storageKey = "surfaceAppearance"

    public static func fromStorage(_ rawValue: String?) -> SurfaceAppearance {
        rawValue.flatMap(SurfaceAppearance.init(rawValue:)) ?? .system
    }
}

/// Effective surface contract combining the user preference with the system
/// Reduce Transparency and Increase Contrast settings.
public struct ResolvedSurfaceAppearance: Equatable, Sendable {
    public let preference: SurfaceAppearance
    public let usesSolidSurfaces: Bool
    public let flattensElevation: Bool
    public let increasesBorderContrast: Bool
    /// System accessibility forces opaque surfaces whatever the preference says.
    public let forcedBySystemAccessibility: Bool

    public init(
        preference: SurfaceAppearance,
        usesSolidSurfaces: Bool,
        flattensElevation: Bool,
        increasesBorderContrast: Bool,
        forcedBySystemAccessibility: Bool
    ) {
        self.preference = preference
        self.usesSolidSurfaces = usesSolidSurfaces
        self.flattensElevation = flattensElevation
        self.increasesBorderContrast = increasesBorderContrast
        self.forcedBySystemAccessibility = forcedBySystemAccessibility
    }

    public static let systemDefault = resolve(
        preference: .system,
        reduceTransparency: false,
        increasedContrast: false)

    /// The choice Settings shows: Solid, locked, while system accessibility forces opaque surfaces.
    public var displayedPreference: SurfaceAppearance {
        forcedBySystemAccessibility ? .solid : preference
    }

    /// Hairline color for cards and solid panels, darkened under Increase Contrast.
    public var hairlineBorderColor: Color {
        increasesBorderContrast ? PVDesign.line2 : PVDesign.line
    }

    /// Stroke width for panels that substitute borders for translucent depth.
    public var solidPanelBorderWidth: CGFloat {
        increasesBorderContrast ? 1 : 0.75
    }

    public static func resolve(
        preference: SurfaceAppearance,
        reduceTransparency: Bool,
        increasedContrast: Bool
    ) -> ResolvedSurfaceAppearance {
        let accessibilityForcesSolid = reduceTransparency || increasedContrast
        return ResolvedSurfaceAppearance(
            preference: preference,
            usesSolidSurfaces: preference == .solid || accessibilityForcesSolid,
            flattensElevation: preference == .solid || increasedContrast,
            increasesBorderContrast: increasedContrast,
            forcedBySystemAccessibility: accessibilityForcesSolid)
    }
}

private struct PVSurfaceAppearanceKey: EnvironmentKey {
    static let defaultValue: ResolvedSurfaceAppearance = .systemDefault
}

public extension EnvironmentValues {
    var pvSurfaceAppearance: ResolvedSurfaceAppearance {
        get { self[PVSurfaceAppearanceKey.self] }
        set { self[PVSurfaceAppearanceKey.self] = newValue }
    }
}

private struct PortavozSurfaceAppearanceModifier: ViewModifier {
    @AppStorage(SurfaceAppearance.storageKey) private var appearanceRaw =
        SurfaceAppearance.system.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        content.environment(
            \.pvSurfaceAppearance,
            .resolve(
                preference: .fromStorage(appearanceRaw),
                reduceTransparency: reduceTransparency,
                increasedContrast: colorSchemeContrast == .increased))
    }
}

private struct PVMaterialFallbackSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let fallback: AnyShapeStyle

    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if surfaceAppearance.usesSolidSurfaces {
                    shape.fill(PVDesign.card)
                } else {
                    shape.fill(fallback)
                }
            }
            .overlay {
                if surfaceAppearance.usesSolidSurfaces {
                    shape.strokeBorder(
                        surfaceAppearance.hairlineBorderColor,
                        lineWidth: surfaceAppearance.solidPanelBorderWidth)
                }
            }
    }
}

private struct PVWindowBackdropSurfaceModifier: ViewModifier {
    let background: Color

    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    func body(content: Content) -> some View {
        content.background {
            if surfaceAppearance.usesSolidSurfaces {
                background.ignoresSafeArea()
            }
        }
    }
}

#if os(macOS)
/// Branches only on values, never around `content`, so flipping the
/// appearance keeps the wrapped window's view identity and state.
private struct PVWindowToolbarSurfaceModifier: ViewModifier {
    let background: Color

    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    @ViewBuilder
    func body(content: Content) -> some View {
        let solid = surfaceAppearance.usesSolidSurfaces
        let decorated = content
            .toolbarBackground(solid ? AnyShapeStyle(background) : AnyShapeStyle(.bar), for: .windowToolbar)
            .toolbarBackgroundVisibility(solid ? .visible : .automatic, for: .windowToolbar)
        if #available(macOS 26, *) {
            decorated.scrollEdgeEffectHidden(solid, for: .top)
        } else {
            decorated
        }
    }
}
#endif

public extension View {
    /// Resolves and injects the effective surface appearance for this view tree.
    func portavozSurfaceAppearance() -> some View {
        modifier(PortavozSurfaceAppearanceModifier())
    }

    /// Floating panel backdrop: system material in Glass mode, opaque card with border in Solid mode.
    func pvFloatingPanelSurface(
        cornerRadius: CGFloat,
        material: Material = .regularMaterial
    ) -> some View {
        modifier(
            PVMaterialFallbackSurfaceModifier(
                cornerRadius: cornerRadius,
                fallback: AnyShapeStyle(material)))
    }

    /// Translucent card backdrop on paper that becomes opaque card surface in Solid mode.
    func pvSubtleCardSurface(cornerRadius: CGFloat) -> some View {
        modifier(
            PVMaterialFallbackSurfaceModifier(
                cornerRadius: cornerRadius,
                fallback: AnyShapeStyle(.background.opacity(0.45))))
    }

    /// MenuBarExtra panel background that becomes opaque paper in Solid mode.
    func pvMenuBarSurface() -> some View {
        pvWindowBackdropSurface(PVDesign.paper)
    }

    /// Window root backdrop that stays system-native in Glass mode and opaque paper in Solid mode.
    func pvWindowBackdropSurface(_ background: Color = PVDesign.paper) -> some View {
        modifier(PVWindowBackdropSurfaceModifier(background: background))
    }

    #if os(macOS)
    /// Window toolbar chrome that enforces opaque paper and disables soft glass edge blur in Solid mode.
    func pvWindowToolbarSurface(_ background: Color = PVDesign.paper) -> some View {
        modifier(PVWindowToolbarSurfaceModifier(background: background))
    }
    #endif

    /// Standardizes sheet presentation chrome onto opaque paper when Solid surfaces are active.
    func pvSheetSurface() -> some View {
        pvWindowBackdropSurface(PVDesign.paper).portavozSurfaceAppearance()
    }

    /// Standardizes popover chrome onto opaque paper when Solid surfaces are active.
    func pvPopoverSurface() -> some View {
        pvWindowBackdropSurface(PVDesign.paper).portavozSurfaceAppearance()
    }
}

public extension ToolbarContent {
    @ToolbarContentBuilder
    func pvSharedBackgroundHidden(_ hidden: Bool) -> some ToolbarContent {
        if #available(macOS 26, iOS 26, *) {
            sharedBackgroundVisibility(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }
}
