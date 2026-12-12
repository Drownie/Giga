import CryptoKit
import Foundation
import XCTest

@testable import GigaTranscription

final class ModelManagerTests: XCTestCase {
    private var tempRoot: URL!
    private var manager: ModelManager!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaModelTests-\(UUID().uuidString)", isDirectory: true)
        manager = ModelManager(modelsDirectory: tempRoot)
        try manager.ensureModelsDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testCatalogDefaultsAndOfflineIntegrityCheck() throws {
        XCTAssertEqual(ModelCatalog.whisperModels.filter(\.isDefault).map(\.id), ["large-v3-turbo-q8_0"])
        XCTAssertNotNil(ModelCatalog.spec(for: "large-v3-turbo-q5_0"))
        XCTAssertNotNil(ModelCatalog.spec(for: "large-v3-turbo-fp16"))
        XCTAssertNotNil(ModelCatalog.spec(for: "silero-vad-v6.2.0"))

        let payload = Data("offline-whisper-model-test-payload".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        let spec = WhisperModelSpec(
            id: "test-model",
            displayName: "Test Model",
            filename: "test-model.bin",
            downloadURL: URL(string: "https://example.invalid/test-model.bin")!,
            expectedBytes: Int64(payload.count),
            sha256: digest,
            isDefault: false,
            isVAD: false,
            summary: "Test"
        )

        XCTAssertFalse(manager.isInstalled(spec))
        let destURL = manager.localURL(for: spec)
        try payload.write(to: destURL)

        XCTAssertTrue(manager.isInstalled(spec))
        XCTAssertTrue(try manager.verifyIntegrity(of: spec))

        // Corrupt 1 byte and verify integrity catches it.
        var corrupted = payload
        corrupted[0] ^= 0xFF
        try corrupted.write(to: destURL)
        XCTAssertFalse(try manager.verifyIntegrity(of: spec))

        try manager.deleteModel(spec)
        XCTAssertFalse(manager.isInstalled(spec))
    }
}
