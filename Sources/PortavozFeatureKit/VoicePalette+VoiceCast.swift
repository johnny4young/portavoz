import ApplicationKit
import PortavozDesignKit
import SwiftUI

public extension VoicePalette {
    static func color(_ tint: VoiceCast.Tint, colorScheme: ColorScheme) -> Color {
        switch tint {
        case .you: return me
        case .grey: return unnamed
        case .hue(let index): return hue(at: index, colorScheme: colorScheme)
        }
    }
}
