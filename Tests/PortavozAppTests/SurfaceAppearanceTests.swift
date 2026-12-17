import AppKit
import SwiftUI
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class SurfaceAppearanceTests: XCTestCase {
    func testDefaultPreferenceIsSystemAndUnknownStorageFallsBackToSystem() {
        let suite = makeIsolatedDefaults()
        XCTAssertEqual(SurfaceAppearance.current(in: suite.defaults), .system)
        XCTAssertEqual(SurfaceAppearance.fromStorage(nil), .system)
        XCTAssertEqual(SurfaceAppearance.fromStorage(""), .system)
        XCTAssertEqual(SurfaceAppearance.fromStorage("legacy-glass"), .system)
    }

    func testSavingPreferencePersistsAcrossDefaultsReopen() {
        let suite = makeIsolatedDefaults()
        SurfaceAppearance.save(.solid, in: suite.defaults)

        XCTAssertEqual(SurfaceAppearance.current(in: suite.reopen()), .solid)
        SurfaceAppearance.save(.system, in: suite.reopen())
        XCTAssertEqual(SurfaceAppearance.current(in: suite.defaults), .system)
    }

    func testResolvePreservesGlassOnMacOS26AndTranslucentFallbackOnMacOS15() {
        let mac26System = ResolvedSurfaceAppearance.resolve(
            preference: .system,
            reduceTransparency: false,
            increasedContrast: false,
            supportsLiquidGlass: true)
        XCTAssertFalse(mac26System.usesSolidSurfaces)
        XCTAssertTrue(mac26System.usesGlassChrome)
        XCTAssertTrue(mac26System.usesTranslucentMaterials)
        XCTAssertFalse(mac26System.flattensElevation)
        XCTAssertFalse(mac26System.increasesBorderContrast)
        XCTAssertFalse(mac26System.forcedBySystemAccessibility)

        let mac15System = ResolvedSurfaceAppearance.resolve(
            preference: .system,
            reduceTransparency: false,
            increasedContrast: false,
            supportsLiquidGlass: false)
        XCTAssertFalse(mac15System.usesSolidSurfaces)
        XCTAssertFalse(mac15System.usesGlassChrome)
        XCTAssertTrue(mac15System.usesTranslucentMaterials)
        XCTAssertFalse(mac15System.flattensElevation)
        XCTAssertFalse(mac15System.increasesBorderContrast)
        XCTAssertFalse(mac15System.forcedBySystemAccessibility)
    }

    func testResolveSolidModeDisablesGlassAndFlattensElevationAcrossOSVersions() {
        for supportsLiquidGlass in [false, true] {
            let resolved = ResolvedSurfaceAppearance.resolve(
                preference: .solid,
                reduceTransparency: false,
                increasedContrast: false,
                supportsLiquidGlass: supportsLiquidGlass)
            XCTAssertTrue(resolved.usesSolidSurfaces)
            XCTAssertFalse(resolved.usesGlassChrome)
            XCTAssertFalse(resolved.usesTranslucentMaterials)
            XCTAssertTrue(resolved.flattensElevation)
            XCTAssertFalse(resolved.increasesBorderContrast)
            XCTAssertFalse(resolved.forcedBySystemAccessibility)
            XCTAssertEqual(resolved.solidPanelBorderWidth, 0.75)
            XCTAssertEqual(resolved.raisedBorderWidth, 0.5)
        }
    }

    func testAccessibilityReduceTransparencyAndIncreaseContrastOverrideSystemPreference() {
        let reduced = ResolvedSurfaceAppearance.resolve(
            preference: .system,
            reduceTransparency: true,
            increasedContrast: false,
            supportsLiquidGlass: true)
        XCTAssertTrue(reduced.usesSolidSurfaces)
        XCTAssertFalse(reduced.usesGlassChrome)
        XCTAssertFalse(reduced.usesTranslucentMaterials)
        XCTAssertFalse(reduced.flattensElevation)
        XCTAssertFalse(reduced.increasesBorderContrast)
        XCTAssertTrue(reduced.forcedBySystemAccessibility)

        let highContrast = ResolvedSurfaceAppearance.resolve(
            preference: .system,
            reduceTransparency: false,
            increasedContrast: true,
            supportsLiquidGlass: true)
        XCTAssertTrue(highContrast.usesSolidSurfaces)
        XCTAssertFalse(highContrast.usesGlassChrome)
        XCTAssertFalse(highContrast.usesTranslucentMaterials)
        XCTAssertTrue(highContrast.flattensElevation)
        XCTAssertTrue(highContrast.increasesBorderContrast)
        XCTAssertTrue(highContrast.forcedBySystemAccessibility)
        XCTAssertEqual(highContrast.solidPanelBorderWidth, 1)
        XCTAssertEqual(highContrast.raisedBorderWidth, 1)

        // When the user explicitly chose Solid, system accessibility is not overriding their choice.
        let explicitSolid = ResolvedSurfaceAppearance.resolve(
            preference: .solid,
            reduceTransparency: true,
            increasedContrast: true,
            supportsLiquidGlass: true)
        XCTAssertTrue(explicitSolid.usesSolidSurfaces)
        XCTAssertTrue(explicitSolid.flattensElevation)
        XCTAssertTrue(explicitSolid.increasesBorderContrast)
        XCTAssertFalse(explicitSolid.forcedBySystemAccessibility)
    }

    func testSolidSurfaceTokensAreOpaqueInLightAndDarkAppearances() throws {
        let opaqueSurfaces: [(String, Color)] = [
            ("paper", PVDesign.paper),
            ("paperSunk", PVDesign.paperSunk),
            ("card", PVDesign.card),
            ("raise", PVDesign.raise),
            ("greenBg", PVDesign.greenBg)
        ]
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var alphas: [String: CGFloat] = [:]
            appearance.performAsCurrentDrawingAppearance {
                for (name, color) in opaqueSurfaces {
                    let rgb = NSColor(color).usingColorSpace(.deviceRGB)
                    alphas[name] = rgb?.alphaComponent ?? -1
                }
            }
            for (name, alpha) in alphas {
                XCTAssertEqual(
                    alpha, 1.0, accuracy: 0.001,
                    "\(name) must remain opaque in \(appearanceName.rawValue)")
            }
        }
    }
}
