#if canImport(FoundationModels)
import FoundationModels
import XCTest

@testable import IntelligenceKit

final class FoundationModelRecoveryTests: XCTestCase {
    func testLegacyGenerationErrorsKeepTheirRecovery() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("FoundationModels needs macOS 26") }
        typealias Legacy = LanguageModelSession.GenerationError
        let context = Legacy.Context(debugDescription: "test")

        XCTAssertEqual(
            FoundationModelRecovery(Legacy.exceededContextWindowSize(context)), .shrinkPrompt)
        XCTAssertEqual(
            FoundationModelRecovery(Legacy.decodingFailure(context)), .retryWithoutSchema)
        XCTAssertEqual(
            FoundationModelRecovery(Legacy.unsupportedGuide(context)), .retryWithoutSchema)
        XCTAssertNil(FoundationModelRecovery(Legacy.rateLimited(context)))
        XCTAssertNil(FoundationModelRecovery(CancellationError()))
    }

    #if compiler(>=6.4)
    func testMacOS27ErrorsRecoverLikeTheOnesTheyReplace() throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("The new errors need macOS 27") }

        XCTAssertEqual(
            FoundationModelRecovery(
                LanguageModelError.contextSizeExceeded(
                    .init(contextSize: 4096, tokenCount: 5000, debugDescription: "test"))),
            .shrinkPrompt)
        XCTAssertEqual(
            FoundationModelRecovery(
                GeneratedContent.ParsingError(rawContent: "{", debugDescription: "test")),
            .retryWithoutSchema)
        XCTAssertEqual(
            FoundationModelRecovery(
                LanguageModelError.unsupportedGenerationGuide(
                    .init(schemaName: nil, debugDescription: "test"))),
            .retryWithoutSchema)
        XCTAssertNil(
            FoundationModelRecovery(LanguageModelError.timeout(.init(debugDescription: "test"))))
    }
    #endif
}
#endif
