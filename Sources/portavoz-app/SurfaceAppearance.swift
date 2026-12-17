import Foundation
import SwiftUI

/// Per-app window, panel, and floating control surface preference.
enum SurfaceAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case solid

    static let storageKey = "surfaceAppearance"

    var id: String { rawValue }

    static func fromStorage(_ rawValue: String?) -> SurfaceAppearance {
        guard let rawValue,
              let value = SurfaceAppearance(rawValue: rawValue)
        else {
            return .system
        }
        return value
    }

    static func current(in defaults: UserDefaults = .standard) -> SurfaceAppearance {
        fromStorage(defaults.string(forKey: storageKey))
    }

    static func save(_ appearance: SurfaceAppearance, in defaults: UserDefaults = .standard) {
        defaults.set(appearance.rawValue, forKey: storageKey)
    }

    var titleKey: String {
        switch self {
        case .system: "Glass / System"
        case .solid: "Solid / Flat"
        }
    }

    var accessibilityIdentifierSuffix: String {
        switch self {
        case .system: "system"
        case .solid: "solid"
        }
    }
}

/// Effective surface contract combining the user preference, system
/// accessibility settings, and OS Liquid Glass availability.
struct ResolvedSurfaceAppearance: Equatable, Sendable {
    let preference: SurfaceAppearance
    let usesSolidSurfaces: Bool
    let usesGlassChrome: Bool
    let usesTranslucentMaterials: Bool
    let flattensElevation: Bool
    let increasesBorderContrast: Bool
    let forcedBySystemAccessibility: Bool

    static var runtimeSupportsLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return true
        }
        return false
    }

    static let systemDefault = resolve(
        preference: .system,
        reduceTransparency: false,
        increasedContrast: false,
        supportsLiquidGlass: runtimeSupportsLiquidGlass)

    /// Hairline color for cards and solid panels, darkened under Increase Contrast.
    var hairlineBorderColor: Color {
        increasesBorderContrast ? PVDesign.line2 : PVDesign.line
    }

    /// Stroke width for panels that substitute borders for translucent depth.
    var solidPanelBorderWidth: CGFloat {
        increasesBorderContrast ? 1 : 0.75
    }

    /// Stroke width for raised paper controls and containers.
    var raisedBorderWidth: CGFloat {
        increasesBorderContrast ? 1 : 0.5
    }

    /// System Reduce Transparency and Increase Contrast override
    /// translucent chrome so legibility and contrast contracts hold.
    static func resolve(
        preference: SurfaceAppearance,
        reduceTransparency: Bool,
        increasedContrast: Bool,
        supportsLiquidGlass: Bool = runtimeSupportsLiquidGlass
    ) -> ResolvedSurfaceAppearance {
        let accessibilityForcesSolid = reduceTransparency || increasedContrast
        let usesSolidSurfaces = preference == .solid || accessibilityForcesSolid
        return ResolvedSurfaceAppearance(
            preference: preference,
            usesSolidSurfaces: usesSolidSurfaces,
            usesGlassChrome: supportsLiquidGlass && !usesSolidSurfaces,
            usesTranslucentMaterials: !usesSolidSurfaces,
            flattensElevation: preference == .solid || increasedContrast,
            increasesBorderContrast: increasedContrast,
            forcedBySystemAccessibility: preference == .system && accessibilityForcesSolid)
    }
}

private struct PVSurfaceAppearanceKey: EnvironmentKey {
    static let defaultValue: ResolvedSurfaceAppearance = .systemDefault
}

extension EnvironmentValues {
    var pvSurfaceAppearance: ResolvedSurfaceAppearance {
        get { self[PVSurfaceAppearanceKey.self] }
        set { self[PVSurfaceAppearanceKey.self] = newValue }
    }
}

@propertyWrapper
private struct PVResolvedSurface: DynamicProperty {
    @AppStorage(SurfaceAppearance.storageKey) private var appearanceRaw =
        SurfaceAppearance.system.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var wrappedValue: ResolvedSurfaceAppearance {
        .resolve(
            preference: .fromStorage(appearanceRaw),
            reduceTransparency: reduceTransparency,
            increasedContrast: colorSchemeContrast == .increased)
    }
}

private struct PortavozSurfaceAppearanceModifier: ViewModifier {
    @PVResolvedSurface private var resolved

    func body(content: Content) -> some View {
        content.environment(\.pvSurfaceAppearance, resolved)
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

private struct PVMenuBarSurfaceModifier: ViewModifier {
    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    func body(content: Content) -> some View {
        content.background {
            if surfaceAppearance.usesSolidSurfaces {
                PVDesign.paper.ignoresSafeArea()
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

private struct PVWindowToolbarSurfaceModifier: ViewModifier {
    let background: Color

    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance

    @ViewBuilder
    func body(content: Content) -> some View {
        let decorated = applyToolbarBackground(to: content)
        if #available(macOS 26, *) {
            decorated.scrollEdgeEffectHidden(surfaceAppearance.usesSolidSurfaces, for: .top)
        } else {
            decorated
        }
    }

    @ViewBuilder
    private func applyToolbarBackground(to content: Content) -> some View {
        if surfaceAppearance.usesSolidSurfaces {
            content
                .toolbarBackground(background, for: .windowToolbar)
                .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        } else {
            content
        }
    }
}

private struct PVModalSurfaceModifier: ViewModifier {
    let fillInnerBackground: Bool

    @PVResolvedSurface private var surfaceAppearance

    @ViewBuilder
    func body(content: Content) -> some View {
        let localizedTree = content.portavozSurfaceAppearance()
        if surfaceAppearance.usesSolidSurfaces {
            if fillInnerBackground {
                localizedTree
                    .background(PVDesign.paper)
                    .presentationBackground(PVDesign.paper)
            } else {
                localizedTree.presentationBackground(PVDesign.paper)
            }
        } else {
            localizedTree
        }
    }
}

extension View {
    /// Resolves and injects the effective surface appearance for this view tree.
    func portavozSurfaceAppearance() -> some View {
        modifier(PortavozSurfaceAppearanceModifier())
    }

    /// Floating NSPanel backdrop: system material in Glass mode, opaque card with border in Solid mode.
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
        modifier(PVMenuBarSurfaceModifier())
    }

    /// Window root backdrop that stays system-native in Glass mode and opaque paper in Solid mode.
    func pvWindowBackdropSurface(_ background: Color = PVDesign.paper) -> some View {
        modifier(PVWindowBackdropSurfaceModifier(background: background))
    }

    /// Window toolbar chrome that enforces opaque paper and disables soft glass edge blur in Solid mode.
    func pvWindowToolbarSurface(_ background: Color = PVDesign.paper) -> some View {
        modifier(PVWindowToolbarSurfaceModifier(background: background))
    }

    /// Standardizes sheet presentation chrome onto opaque paper when Solid surfaces are active.
    func pvSheetSurface() -> some View {
        modifier(PVModalSurfaceModifier(fillInnerBackground: false))
    }

    /// Standardizes popover chrome onto opaque paper when Solid surfaces are active.
    func pvPopoverSurface() -> some View {
        modifier(PVModalSurfaceModifier(fillInnerBackground: true))
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func pvSharedBackgroundHidden(_ hidden: Bool) -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }
}
