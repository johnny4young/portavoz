import AppKit
import SwiftUI
import XCTest

@testable import portavoz_app

final class SurfaceAppearanceTests: XCTestCase {
    func testStoredPreferenceKeepsItsKeyAndUnknownValuesFallBackToSystem() {
        XCTAssertEqual(SurfaceAppearance.storageKey, "surfaceAppearance")
        XCTAssertEqual(SurfaceAppearance.fromStorage("solid"), .solid)
        XCTAssertEqual(SurfaceAppearance.fromStorage(nil), .system)
        XCTAssertEqual(SurfaceAppearance.fromStorage(""), .system)
        XCTAssertEqual(SurfaceAppearance.fromStorage("legacy-glass"), .system)
    }

    func testSystemPreferenceKeepsTranslucentSurfaces() {
        let resolved = ResolvedSurfaceAppearance.resolve(
            preference: .system, reduceTransparency: false, increasedContrast: false)
        XCTAssertEqual(resolved, .systemDefault)
        XCTAssertFalse(resolved.usesSolidSurfaces)
        XCTAssertFalse(resolved.flattensElevation)
        XCTAssertFalse(resolved.increasesBorderContrast)
        XCTAssertFalse(resolved.forcedBySystemAccessibility)
        XCTAssertEqual(resolved.raisedBorderWidth, 0.5)
    }

    func testSolidPreferenceUsesOpaqueFlatSurfaces() {
        let resolved = ResolvedSurfaceAppearance.resolve(
            preference: .solid, reduceTransparency: false, increasedContrast: false)
        XCTAssertTrue(resolved.usesSolidSurfaces)
        XCTAssertTrue(resolved.flattensElevation)
        XCTAssertFalse(resolved.increasesBorderContrast)
        XCTAssertFalse(resolved.forcedBySystemAccessibility)
        XCTAssertEqual(resolved.solidPanelBorderWidth, 0.75)
        XCTAssertEqual(resolved.raisedBorderWidth, 0.5)
    }

    func testReduceTransparencyAndIncreaseContrastForceSolidWhateverThePreference() {
        for preference in [SurfaceAppearance.system, .solid] {
            let reduced = ResolvedSurfaceAppearance.resolve(
                preference: preference, reduceTransparency: true, increasedContrast: false)
            XCTAssertTrue(reduced.usesSolidSurfaces)
            XCTAssertEqual(reduced.flattensElevation, preference == .solid)
            XCTAssertFalse(reduced.increasesBorderContrast)
            XCTAssertTrue(reduced.forcedBySystemAccessibility)

            let highContrast = ResolvedSurfaceAppearance.resolve(
                preference: preference, reduceTransparency: false, increasedContrast: true)
            XCTAssertTrue(highContrast.usesSolidSurfaces)
            XCTAssertTrue(highContrast.flattensElevation)
            XCTAssertTrue(highContrast.increasesBorderContrast)
            XCTAssertTrue(highContrast.forcedBySystemAccessibility)
            XCTAssertEqual(highContrast.solidPanelBorderWidth, 1)
            XCTAssertEqual(highContrast.raisedBorderWidth, 1)
        }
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
