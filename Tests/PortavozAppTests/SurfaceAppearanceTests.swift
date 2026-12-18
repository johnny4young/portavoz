import AppKit
import Observation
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

    func testSettingsShowsLockedSolidWhileAccessibilityForcesOpaqueSurfaces() {
        for preference in [SurfaceAppearance.system, .solid] {
            let free = ResolvedSurfaceAppearance.resolve(
                preference: preference, reduceTransparency: false, increasedContrast: false)
            XCTAssertEqual(free.displayedPreference, preference)
            for (reduce, contrast) in [(true, false), (false, true)] {
                let forced = ResolvedSurfaceAppearance.resolve(
                    preference: preference, reduceTransparency: reduce, increasedContrast: contrast)
                XCTAssertEqual(forced.displayedPreference, .solid)
            }
        }
    }

    /// Flipping the surface must not swap the wrapped tree, or windows lose
    /// scroll, focus and typed text.
    @MainActor
    func testFlippingSurfaceKeepsWrappedViewIdentity() async {
        let host = SurfaceFlipHost()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SurfaceFlipRoot(host: host))
        await settle(window)
        XCTAssertEqual(host.appearances, 1)

        for preference in [SurfaceAppearance.solid, .system, .solid] {
            host.resolved = .resolve(
                preference: preference, reduceTransparency: false, increasedContrast: false)
            await settle(window)
        }
        XCTAssertEqual(host.appearances, 1, "a surface flip must keep the wrapped view's identity")
        window.close()
    }

    @MainActor
    private func settle(_ window: NSWindow) async {
        for _ in 0..<3 {
            try? await Task.sleep(for: .milliseconds(30))
            window.contentView?.layoutSubtreeIfNeeded()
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

@MainActor
@Observable
private final class SurfaceFlipHost {
    var resolved = ResolvedSurfaceAppearance.systemDefault
    var appearances = 0
}

private struct SurfaceFlipRoot: View {
    let host: SurfaceFlipHost

    var body: some View {
        Color.clear
            .onAppear { host.appearances += 1 }
            .pvWindowToolbarSurface()
            .pvWindowBackdropSurface()
            .environment(\.pvSurfaceAppearance, host.resolved)
    }
}
