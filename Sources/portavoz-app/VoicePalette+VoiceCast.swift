import ApplicationKit
import PortavozDesignKit
import SwiftUI

extension VoicePalette {
    static func color(_ tint: VoiceCast.Tint, colorScheme: ColorScheme) -> Color {
        switch tint {
        case .you: me
        case .grey: unnamed
        case .hue(let index): hue(index, colorScheme: colorScheme)
        }
    }
}
