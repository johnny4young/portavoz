import SwiftUI
import PortavozDesignKit

/// Settings › General › Appearance: switches between Liquid Glass / system
/// materials and opaque Solid / Flat chrome while honoring system accessibility.
struct SettingsAppearanceSection: View {
    @Environment(\.pvSurfaceAppearance) private var surfaceAppearance
    @AppStorage(SurfaceAppearance.storageKey) private var surfaceAppearanceRaw =
        SurfaceAppearance.system.rawValue

    var body: some View {
        Section("Appearance") {
            Picker("Surface appearance", selection: surfaceAppearanceBinding) {
                Text("Glass / System").tag(SurfaceAppearance.system)
                Text("Solid / Flat").tag(SurfaceAppearance.solid)
            }
            .pickerStyle(.segmented)
            .disabled(surfaceAppearance.forcedBySystemAccessibility)
            .accessibilityIdentifier("settings-surface-appearance-picker")
        }
    }

    private var surfaceAppearanceBinding: Binding<SurfaceAppearance> {
        Binding(
            get: { surfaceAppearance.displayedPreference },
            set: { surfaceAppearanceRaw = $0.rawValue })
    }
}
