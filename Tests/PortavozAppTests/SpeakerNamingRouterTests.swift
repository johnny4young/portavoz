import ApplicationKit
import Foundation
import XCTest

@testable import portavoz_app

final class SpeakerNamingRouterTests: XCTestCase {
    private let mlxDirectory = URL(fileURLWithPath: "/verified/qwen", isDirectory: true)

    func testReadySelectedEngineAnswers() async throws {
        let probe = Self.probe(apple: true, mlx: mlxDirectory, ollamaModels: ["llama3.2"])
        let mlx = try await SpeakerNamingRouter.route(engine: .mlx, ollamaModel: nil, probe: probe)
        let ollama = try await SpeakerNamingRouter.route(engine: .ollama, ollamaModel: "llama3.2", probe: probe)
        let apple = try await SpeakerNamingRouter.route(engine: .appleOnDevice, ollamaModel: nil, probe: probe)

        XCTAssertEqual(mlx, .mlx(mlxDirectory))
        XCTAssertEqual(ollama, .ollama(model: "llama3.2"))
        XCTAssertEqual(apple, .appleOnDevice)
    }

    func testEngineThatCannotRunFallsBackToAppleOnDevice() async throws {
        let probe = Self.probe(apple: true, mlx: nil, ollamaModels: [])

        let mlx = try await SpeakerNamingRouter.route(engine: .mlx, ollamaModel: nil, probe: probe)
        let ollamaDown = try await SpeakerNamingRouter.route(engine: .ollama, ollamaModel: "llama3.2", probe: probe)
        let ollamaUnset = try await SpeakerNamingRouter.route(engine: .ollama, ollamaModel: "  ", probe: probe)

        XCTAssertEqual(mlx, .appleOnDevice, "an undownloaded MLX model must not block Suggest names")
        XCTAssertEqual(ollamaDown, .appleOnDevice, "a stopped Ollama or missing model must not block Suggest names")
        XCTAssertEqual(ollamaUnset, .appleOnDevice)
    }

    func testSetupErrorOnlyWhenNoEngineCanRun() async throws {
        let probe = Self.probe(apple: false, mlx: nil, ollamaModels: [])

        do {
            _ = try await SpeakerNamingRouter.route(engine: .mlx, ollamaModel: nil, probe: probe)
            XCTFail("MLX without a model and without Apple must ask for setup")
        } catch {
            XCTAssertEqual(error as? SpeakerNamingSetupError, .setupRequired(.mlxModelNotDownloaded))
        }
        do {
            _ = try await SpeakerNamingRouter.route(engine: .ollama, ollamaModel: nil, probe: probe)
            XCTFail("Ollama without a model and without Apple must ask for setup")
        } catch {
            XCTAssertEqual(error as? SpeakerNamingSetupError, .setupRequired(.ollamaModelNotSelected))
        }
        let configured = try await SpeakerNamingRouter.route(engine: .ollama, ollamaModel: "llama3.2", probe: probe)
        XCTAssertEqual(configured, .ollama(model: "llama3.2"), "a configured model still reports its own failure")
    }

    func testOllamaModelMatchesItsImplicitLatestTag() {
        XCTAssertTrue(SpeakerNamingEngineProbe.ollamaLists("llama3.2", in: ["llama3.2:latest"]))
        XCTAssertTrue(SpeakerNamingEngineProbe.ollamaLists("qwen3:8b", in: ["qwen3:8b"]))
        XCTAssertFalse(SpeakerNamingEngineProbe.ollamaLists("qwen3:8b", in: ["qwen3:4b"]))
    }

    private static func probe(apple: Bool, mlx: URL?, ollamaModels: [String]) -> SpeakerNamingEngineProbe {
        SpeakerNamingEngineProbe(
            appleUnavailableReason: { apple ? nil : "this device does not support Apple Intelligence" },
            mlxDirectory: { mlx },
            ollamaHasModel: { model in
                SpeakerNamingEngineProbe.ollamaLists(model, in: ollamaModels)
            })
    }
}
