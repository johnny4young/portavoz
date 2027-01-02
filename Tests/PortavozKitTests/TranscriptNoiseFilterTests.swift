import XCTest

@testable import PortavozCore

final class TranscriptNoiseFilterTests: XCTestCase {
    private func noise(_ t: String, _ c: Double?) -> Bool {
        TranscriptNoiseFilter.isLikelyNoise(text: t, confidence: c, keepsNumericReplies: true)
    }

    func testOwnedTokenFragmentsRequireTheExistingConfidenceFloor() {
        for text in ["I", "a", ".", ",", "€", "s"] {
            XCTAssertFalse(TranscriptNoiseFilter.isLikelyNoise(
                text: text, confidence: 0.9, allowsTokenFragments: true), text)
            XCTAssertTrue(TranscriptNoiseFilter.isLikelyNoise(
                text: text, confidence: 0.2, allowsTokenFragments: true), text)
            XCTAssertTrue(TranscriptNoiseFilter.isLikelyNoise(
                text: text, confidence: nil, allowsTokenFragments: true), text)
            XCTAssertTrue(noise(text, 0.9), "Phrase policy is unchanged: " + text)
        }
        for allows in [false, true] {
            for (confidence, isNoise) in [(0.9, false), (0.2, true), (nil, true)] as [(Double?, Bool)] {
                XCTAssertEqual(TranscriptNoiseFilter.isLikelyNoise(
                    text: "2", confidence: confidence, allowsTokenFragments: allows,
                    keepsNumericReplies: true), isNoise)
            }
        }
        XCTAssertTrue(TranscriptNoiseFilter.isLikelyNoise(
            text: " ", confidence: 1, allowsTokenFragments: true))
    }

    func testNumericRepliesSurviveAtOrAboveConfidenceFloor() {
        let floor = TranscriptNoiseFilter.confidenceFloor
        for text in ["50.", "2027.", "15%", "$1.500.000", "10:30.", "20, 30.", "555 0199",
                     "50K", "a 50", "y 20"] {
            XCTAssertFalse(noise(text, 0.97), text)
            XCTAssertFalse(noise(text, floor), text)
            XCTAssertTrue(noise(text, floor - 0.01), text)
        }
    }

    func testOneDigitRepliesNeedTheQuietSpeechScore() {
        for text in ["2", "Q4", "v2", "$5M", "1º"] {
            XCTAssertFalse(noise(text, 0.6), text)
            XCTAssertTrue(noise(text, 0.59), text)
            XCTAssertTrue(noise(text, 0.54), text)
        }
    }

    func testCallersThatDoNotKeepRepliesSeeNumbersAsNoise() {
        for text in ["50.", "2027.", "555 01 99", "1", "10%"] {
            for confidence in [0.97, nil] as [Double?] {
                XCTAssertTrue(TranscriptNoiseFilter.isLikelyNoise(text: text, confidence: confidence), text)
            }
        }
    }

    func testNumericRepliesWithoutConfidenceNeedTwoDigits() {
        for text in ["50.", "2027.", "15%", "$1.500.000", "10:30.", "20, 30.", "555 0199",
                     "50K", "a 50", "y 20"] {
            XCTAssertFalse(noise(text, nil), text)
        }
        for text in ["2", "5", "Q4", "v2", "$5M", "1º", "SR2"] {
            XCTAssertTrue(noise(text, nil), text)
        }
    }

    func testNumericExceptionDoesNotKeepLoneLettersOrPunctuation() {
        for text in ["R", "I", "a", ".", ",", "€", "$", "%", "—", "", " ", "½", "²"] {
            XCTAssertTrue(noise(text, 0.97), text)
            XCTAssertTrue(noise(text, nil), text)
        }
        XCTAssertTrue(noise("20, 30, 40, 50.", belowFloor))
    }

    func testNumericExceptionRejectsSoundSymbolAndTagDigitNoise() {
        for text in ["♪ 2", "♪ 22", "♫ 50.", "♪ 2 ♪", "[2]", "(2)",
                     "♩ 2", "♬ 22", "🎵 2", "🎶 50.", "[22", "(2", "22)", "*2*"] {
            XCTAssertTrue(noise(text, 0.9), text)
            XCTAssertTrue(noise(text, nil), text)
        }
    }

    func testRepeatedDigitRunsStayNoise() {
        for text in ["1 1 1", "0, 0, 0, 0.", "20, 20, 20.", "2027. 2027. 2027.", "111111", "0000000000"] {
            XCTAssertTrue(noise(text, 0.97), text)
            XCTAssertTrue(noise(text, nil), text)
        }
        for text in ["42", "3.5", "3,5", "10%", "2027", "555", "1000", "2222", "1.000.000", "20, 20."] {
            XCTAssertFalse(noise(text, 0.9), text)
            XCTAssertFalse(noise(text, nil), text)
        }
        XCTAssertFalse(noise("5", 0.9))
    }

    func testCutAndAlternatingLoopsStayNoise() {
        for text in ["20 20 20 20 2", "1 2 1 2 1 2", "0 0 1 0 0"] {
            XCTAssertTrue(noise(text, 0.97), text)
            XCTAssertTrue(noise(text, nil), text)
        }
        for text in ["555 01 99", "555 0199", "+1 415 555 0199", "11/11/11", "12/12/2027", "10 10 2027"] {
            XCTAssertFalse(noise(text, 0.9), text)
        }
    }

    func testArabicIndicDecimalDigitsCountAsNumericReplies() {
        XCTAssertFalse(noise("١٢", 0.9))
        XCTAssertFalse(noise("١٢", nil))
        XCTAssertTrue(noise("١٢", belowFloor))
    }

    func testLoneLettersAreNoiseRegardlessOfConfidence() {
        // Field garbage from a barely-used mic — single letters even at mid confidence.
        XCTAssertTrue(noise("R", 0.52))
        XCTAssertTrue(noise("E", 0.18))
        XCTAssertTrue(noise("D", 0.54))
        XCTAssertTrue(noise("", 0.9))
        XCTAssertTrue(noise("—", 0.9))
    }

    func testShortNoVowelTokensAreNoise() {
        XCTAssertTrue(noise("SR", 0.38))
        XCTAssertTrue(noise("MK", 0.38))
    }

    func testConfidentShortWordsAndAcronymsAreKept() {
        XCTAssertFalse(noise("OK", 0.8))
        XCTAssertFalse(noise("AI", 0.8))
        XCTAssertFalse(noise("ML", 0.8))
    }

    func testLowConfidenceFragmentsAreNoise() {
        XCTAssertTrue(noise("TO", 0.21))
        XCTAssertTrue(noise("IT'NAKE THINKE", 0.36))
        XCTAssertTrue(noise("YOU MAY IGHT", 0.37))
        XCTAssertTrue(noise("THE PARE", 0.36))
    }

    func testLowConfidenceSentenceIsNotDeletedWholesale() {
        XCTAssertFalse(noise(
            "The rollout still needs approval from the security team.", 0.36))
    }

    private let belowFloor = TranscriptNoiseFilter.confidenceFloor / 2

    func testLowConfidenceShortRepliesAreKept() {
        for text in ["Sí.", "sí, claro", "No.", "Okay.", "Yes, sure.", "De acuerdo.",
                     "Got it.", "Mhm.", "Uh-huh", "Uh huh.", "Mm hmm.", "Mhmm.", "Mm-hm",
                     "Vale, perfecto", "Todavía no."] {
            XCTAssertFalse(noise(text, belowFloor), text)
            XCTAssertFalse(TranscriptNoiseFilter.isLikelyNoise(
                text: text, confidence: belowFloor, allowsTokenFragments: true), text)
        }
    }

    func testShortRepliesBelowTheirOwnFloorAreNoise() {
        let guess = TranscriptNoiseFilter.shortReplyFloor / 2
        for text in ["Okay.", "Sí.", "No.", "Mhm.", "De acuerdo."] {
            XCTAssertTrue(noise(text, guess), text)
        }
        XCTAssertFalse(noise("Okay.", TranscriptNoiseFilter.shortReplyFloor))
    }

    func testShortReplyExemptionNeedsTheWholeSegment() {
        XCTAssertTrue(noise("Sí PARE", belowFloor))
        XCTAssertTrue(noise("Okay THINKE", belowFloor))
        XCTAssertTrue(noise("Thank you.", belowFloor), "a common hallucination on silence")
        XCTAssertTrue(noise("Gracias.", belowFloor))
    }

    func testRealSpeechIsKept() {
        XCTAssertFalse(noise("You can do that one, okay?", 0.66))
        XCTAssertFalse(noise("Okay.", 0.72))
        XCTAssertFalse(noise("Hi", 0.8))  // real short word with a vowel
        XCTAssertFalse(noise("Let's ship it Monday.", 0.6))
        XCTAssertFalse(noise("Revisemos el presupuesto.", 0.7))  // Spanish, accents
    }

    func testUppercaseVowelsCountAsVowels() {
        // The vowel set is lowercase and the text is case-folded before the
        // lookup, so an UPPERCASE acronym with a vowel is NOT shape-junk.
        // Pinned with no confidence, where the shape rule alone decides —
        // that is the branch the folding actually feeds.
        XCTAssertFalse(noise("AI", nil))
        XCTAssertFalse(noise("OK", nil))
        XCTAssertTrue(noise("MK", nil))  // contrast: same shape, no vowel
    }

    func testMissingConfidenceFallsBackToShape() {
        // With no confidence we only drop the obvious shape-junk, never real words.
        XCTAssertTrue(noise("R", nil))
        XCTAssertFalse(noise("You can do that one, okay?", nil))
    }
}

final class TranscriptContentPolicyTests: XCTestCase {
    func testPunctuationSymbolsAndEmojiHaveNoLexicalContent() {
        for text in ["", " ", ".", "...", "—", "¿?", "👏"] {
            XCTAssertFalse(TranscriptContentPolicy.hasLexicalContent(text), text)
        }
    }

    func testLettersDigitsAndAccentedSpeechAreLexical() {
        for text in ["a", "2026", "¿Qué pasó?", "ação", "日本語"] {
            XCTAssertTrue(TranscriptContentPolicy.hasLexicalContent(text), text)
        }
    }
}
