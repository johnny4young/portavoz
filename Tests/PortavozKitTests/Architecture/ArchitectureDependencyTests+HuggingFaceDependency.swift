import Foundation
import XCTest

final class HuggingFaceDependencyArchitectureTests: ArchitectureDependencyTestCase {
    /// Statement-anchored and word-bounded so `import MLXHuggingFace` and
    /// commented or quoted mentions never register as direct imports.
    static let huggingFaceImportPattern =
        #"(?m)(?:^|;)[^\S\n]*(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)\n]*\))?\s+)*"#
        + #"(?:(?:public|package|internal|fileprivate|private)\s+)?"#
        + #"import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"#
        + #"(?:`(?:HuggingFaceOAuth|HuggingFace|Hub)`|(?:HuggingFaceOAuth|HuggingFace|Hub)\b)"#

    static let huggingFaceClientPattern =
        #"\b(?:HubApi|HubClient|InferenceClient|OAuthClient)\b"#

    func testHuggingFaceImportBoundaryRecognizesSwiftImportForms() throws {
        let regex = try NSRegularExpression(pattern: Self.huggingFaceImportPattern)
        func matches(_ source: String) -> Bool {
            let code = SwiftSourceScanner.codeOnly(source)
            return regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }

        for source in [
            "import HuggingFace",
            "import HuggingFaceOAuth",
            "import Hub",
            "@preconcurrency import Hub",
            "public import HuggingFace",
            "internal import HuggingFaceOAuth",
            "@_exported import HuggingFace",
            "import struct Hub.HubApi",
            "private import class HuggingFace.HubClient",
            "import Foundation\n@preconcurrency import HuggingFaceOAuth\n",
            "import Foundation; import HuggingFace",
            "@_spi(Internal) import HuggingFace",
            "import\nHuggingFace",
            "import `HuggingFace`",
        ] {
            XCTAssertTrue(matches(source), source)
        }

        for source in [
            "import MLXHuggingFace",
            "import HuggingFaceExtras",
            "import `HuggingFaceExtras`",
            "import HubExtensions",
            "// import HuggingFace",
            "/// Prose citing import Hub",
            "/* import HuggingFaceOAuth */",
            "let pattern = \"import HuggingFace\"",
            "let block = \"\"\"\nimport Hub\n\"\"\"",
        ] {
            XCTAssertFalse(matches(source), source)
        }
    }

    func testHuggingFaceClientBoundaryRecognizesClientReferences() throws {
        let regex = try NSRegularExpression(pattern: Self.huggingFaceClientPattern)
        func matches(_ source: String) -> Bool {
            let code = SwiftSourceScanner.codeOnly(source)
            return regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }

        for source in [
            "let client = HubApi.shared",
            "let hf = HubClient()",
            "let inference = InferenceClient()",
            "let oauth = OAuthClient()",
        ] {
            XCTAssertTrue(matches(source), source)
        }

        for source in [
            "// HubApi.shared",
            "let name = \"OAuthClient\"",
            "struct LocalHubClientWrapper {}",
            "let helper = HubApiHelper()",
        ] {
            XCTAssertFalse(matches(source), source)
        }
    }

    func testSourcesDoNotImportHuggingFaceOrReferenceNetworkClients() throws {
        XCTAssertEqual(
            try Self.sourceMatches(
                under: "Sources", pattern: Self.huggingFaceImportPattern, codeOnly: true),
            [],
            "Portavoz loads local MLX tokenizers through MLXHuggingFace and must not import HuggingFace or Hub directly")
        XCTAssertEqual(
            try Self.sourceMatches(
                under: "Sources", pattern: Self.huggingFaceClientPattern, codeOnly: true),
            [],
            "No Portavoz source file may reference HuggingFace network or OAuth clients")
    }
}
