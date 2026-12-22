import CryptoKit
import Foundation
import PortavozCore
import XCTest

@testable import IntelligenceKit

final class SummaryFingerprintGlossaryTests: XCTestCase {
    func testGlossaryVersionInvalidatesNonEmptyGlossaryWhilePreservingEmptyGlossaryIdentity() {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1", displayName: "Ana")
        let segments = [
            TranscriptSegment(
                meetingID: meetingID, speakerID: speaker.id, channel: .system,
                text: "revisemos el presupuesto", startTime: 0, endTime: 3, isFinal: true)
        ]

        let emptyRequest = SummaryRequest(
            meetingID: meetingID, segments: segments, speakers: [speaker],
            recipe: .general, targetLanguage: "es", glossary: [])
        let transcript = TranscriptFormatter.format(segments: segments, speakers: [speaker])
        let emptyCanonical = [
            SummaryFingerprint.promptVersion,
            "fm",
            emptyRequest.recipe.id,
            "",
            "",
            transcript
        ].joined(separator: "\u{1F}")
        let legacyEmptyDigest = SHA256.hash(data: Data(emptyCanonical.utf8))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(
            SummaryFingerprint.compute(request: emptyRequest, providerID: "fm"),
            legacyEmptyDigest,
            "glossary-free requests must keep their pre-g2 cache identity")

        let glossaryRequest = SummaryRequest(
            meetingID: meetingID, segments: segments, speakers: [speaker],
            recipe: .general, targetLanguage: "es", glossary: ["Parakeet", "Portavoz"])
        let legacyGlossaryCanonical = [
            SummaryFingerprint.promptVersion,
            "fm",
            glossaryRequest.recipe.id,
            glossaryRequest.glossary.joined(separator: ","),
            "",
            transcript
        ].joined(separator: "\u{1F}")
        let legacyGlossaryDigest = SHA256.hash(data: Data(legacyGlossaryCanonical.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let currentGlossaryDigest = SummaryFingerprint.compute(request: glossaryRequest, providerID: "fm")
        XCTAssertNotEqual(
            currentGlossaryDigest,
            legacyGlossaryDigest,
            "non-empty glossaries must invalidate pre-g3 cached summaries")
        XCTAssertNotEqual(currentGlossaryDigest, legacyEmptyDigest)

        let typedRequest = SummaryRequest(
            meetingID: meetingID, segments: segments, speakers: [speaker],
            recipe: .general, targetLanguage: "es",
            glossary: ["Parakeet", "Portavoz"],
            glossaryEntries: [
                GlossaryEntry(canonical: "Parakeet", kind: .product),
                GlossaryEntry(canonical: "Portavoz", kind: .product, aliases: ["porta voz"])
            ])
        let typedDigest = SummaryFingerprint.compute(request: typedRequest, providerID: "fm")
        XCTAssertNotEqual(
            typedDigest,
            currentGlossaryDigest,
            "typing glossary entries or adding aliases/notes must invalidate flat g3 cache entries")
    }

    /// A summary cached under an earlier prompt must not be reused or pivoted.
    func testRetiredPromptVersionsNoLongerMatch() {
        let meetingID = MeetingID()
        let speaker = Speaker(meetingID: meetingID, label: "S1")
        let request = SummaryRequest(
            meetingID: meetingID,
            segments: [
                TranscriptSegment(
                    meetingID: meetingID, speakerID: speaker.id, channel: .system,
                    text: "S1 propone migrar", startTime: 0, endTime: 3, isFinal: true)
            ],
            speakers: [speaker], recipe: .general)
        let current = SummaryFingerprint.compute(request: request, providerID: "fm")
        XCTAssertEqual(
            SummaryFingerprint.retiredPromptVersions, ["p1", "p2"], "each prompt rule change retires the last value")
        XCTAssertFalse(
            SummaryFingerprint.retiredPromptVersions.contains(SummaryFingerprint.promptVersion))
        for retired in SummaryFingerprint.retiredPromptVersions {
            XCTAssertNotEqual(
                SummaryFingerprint.compute(request: request, providerID: "fm", promptVersion: retired),
                current, retired)
        }
    }
}
