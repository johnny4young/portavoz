import Foundation
@testable import IntelligenceKit
import XCTest

/// Which Ollama models leave the Mac (D737).
final class OllamaModelLocalityTests: XCTestCase {
    func testCloudModelsAreMarkedRemoteByMetadataOrByName() {
        let json = """
            {"models":[
              {"name":"llama3.2:latest","size":2019393189,"details":{"parameter_size":"3.2B"}},
              {"name":"gemma4:cloud","size":381},
              {"name":"meeting-notes:latest","size":381,"remote_host":"https://ollama.com:443","remote_model":"gpt-oss:120b"},
              {"name":"empty-metadata","remote_host":"","remote_model":""}
            ]}
            """
        let models = OllamaService.parseModels(Data(json.utf8))
        XCTAssertEqual(models.map(\.isRemote), [false, true, true, false])
    }

    func testOnlyTheTagMakesACloudName() {
        for name in ["gemma4:cloud", "gpt-oss:120b-cloud", " Qwen3-Coder:480B-Cloud ", "ollama.com/library/kimi-k2:cloud"] {
            XCTAssertTrue(OllamaModelLocality.isCloudName(name), name)
        }
        for name in ["llama3.2", "qwen3:8b", "cloud", "my-cloud", "nimbus-cloud:7b", "cloud:5000/llama3.2", ""] {
            XCTAssertFalse(OllamaModelLocality.isCloudName(name), name)
        }
    }

    func testTheListFindsAModelUnderEveryNameOllamaAccepts() {
        let tags = Data("""
            {"models":[
              {"name":"meeting-notes:latest","remote_host":"https://ollama.com:443"},
              {"name":"llama3.2:latest","size":"unknown"}
            ]}
            """.utf8)
        for name in ["meeting-notes", "meeting-notes:latest", "library/meeting-notes", "Meeting-Notes"] {
            XCTAssertEqual(OllamaModelLocality.isListedAsRemote(name, inTags: tags), true, name)
        }
        XCTAssertEqual(OllamaModelLocality.isListedAsRemote("llama3.2", inTags: tags), false)
        XCTAssertEqual(OllamaModelLocality.isListedAsRemote("not-installed", inTags: tags), false)
        XCTAssertNil(OllamaModelLocality.isListedAsRemote("llama3.2", inTags: Data(#"{"error":"no"}"#.utf8)))
    }

    func testNamesMatchNormalizesRegistryCaseAndImplicitLatestTag() {
        for variant in [
            "notes",
            "notes:latest",
            "library/notes",
            "registry.ollama.ai/library/notes:latest",
            "ollama.com/library/Notes",
            "  Notes:Latest  ",
        ] {
            XCTAssertTrue(OllamaModelLocality.namesMatch("notes:latest", variant), variant)
            XCTAssertTrue(OllamaModelLocality.namesMatch(variant, "notes"), variant)
        }
        XCTAssertFalse(OllamaModelLocality.namesMatch("notes:latest", "notes:8b"))
        XCTAssertFalse(OllamaModelLocality.namesMatch("notes:latest", "llama3.2:latest"))
        XCTAssertFalse(OllamaModelLocality.namesMatch("", ""))
        XCTAssertFalse(OllamaModelLocality.namesMatch("   ", "notes"))
    }

    func testFilterLocalModelsHidesCloudNamesAndRenamedAliases() {
        let tags = Data("""
            {"models":[
              {"name":"my-alias:latest","remote_host":"https://ollama.com:443"},
              {"model":"second-alias:latest","remote_model":"gpt-oss:120b"},
              {"name":"llama3.2:latest"},
              {"name":"qwen3:8b"}
            ]}
            """.utf8)
        let input = [
            "gemma4:cloud",
            "llama3.2:latest",
            "library/my-alias",
            "my-alias",
            "qwen3:8b",
            "second-alias",
        ]
        XCTAssertEqual(
            OllamaModelLocality.filterLocalModels(input, inTags: tags),
            ["llama3.2:latest", "qwen3:8b"])
        XCTAssertNil(OllamaModelLocality.filterLocalModels(input, inTags: Data(#"{"error":"not ollama"}"#.utf8)))
    }

    func testCloudNameAndCanonicalStripDigestsAndNormalizeEmptyTags() {
        XCTAssertTrue(OllamaModelLocality.isCloudName("gpt-oss:120b-cloud@sha256:deadbeef"))
        XCTAssertTrue(OllamaModelLocality.isCloudName("ollama.com/library/gemma4:cloud@sha256:abcdef"))
        XCTAssertFalse(OllamaModelLocality.isCloudName("llama3.2:latest@sha256:deadbeef"))

        let tags = Data("""
            {"models":[
              {"name":"my-alias:latest","remote_host":"https://ollama.com:443"},
              {"name":"llama3.2:latest"}
            ]}
            """.utf8)
        for alias in [
            "my-alias:",
            "my-alias:latest@sha256:deadbeef",
            "my-alias@sha256:deadbeef",
            "my-alias:@sha256:deadbeef",
        ] {
            XCTAssertEqual(OllamaModelLocality.isListedAsRemote(alias, inTags: tags), true, alias)
            XCTAssertTrue(OllamaModelLocality.namesMatch(alias, "my-alias:latest"), alias)
        }
        XCTAssertEqual(
            OllamaModelLocality.filterLocalModels(
                [
                    "my-alias:",
                    "my-alias:latest@sha256:deadbeef",
                    "gpt-oss:120b-cloud@sha256:deadbeef",
                    "llama3.2:latest",
                ],
                inTags: tags),
            ["llama3.2:latest"])
    }

    func testBYOKSettingsDetectsCustomLocalPorts() {
        for nonCustom in [
            "http://localhost:11434/v1",
            "http://127.0.0.1:11434/v1",
            "https://api.openai.com/v1",
        ] {
            XCTAssertFalse(BYOKSettings.isCustomLocalPort(URL(string: nonCustom)!), nonCustom)
        }
        for custom in [
            "http://localhost:11435/v1",
            "http://127.0.0.1:1234/v1",
            "http://[::1]:11435/v1",
            "http://localhost/v1",
            "https://localhost:8443/v1",
        ] {
            XCTAssertTrue(BYOKSettings.isCustomLocalPort(URL(string: custom)!), custom)
        }
    }
}
