import Foundation
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class VoiceAutoNamingPreferenceTests: XCTestCase {
    func testTheInitialValueSurvivesForgettingEveryVoice() {
        for hadGallery in [true, false] {
            let defaults = makeIsolatedDefaults().defaults

            VoiceAutoNamingPreference.latchIfUnset(defaults: defaults, existingVoiceGalleryExists: hadGallery)
            // The next launch finds the opposite: voices forgotten, or a first one saved.
            VoiceAutoNamingPreference.latchIfUnset(defaults: defaults, existingVoiceGalleryExists: !hadGallery)
            XCTAssertEqual(VoiceAutoNamingPreference.isEnabled(defaults: defaults), hadGallery)

            VoiceAutoNamingPreference.setEnabled(!hadGallery, defaults: defaults)
            XCTAssertEqual(VoiceAutoNamingPreference.isEnabled(defaults: defaults), !hadGallery)
        }
    }
}
