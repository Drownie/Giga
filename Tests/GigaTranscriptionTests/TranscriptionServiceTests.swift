import AVFoundation
import CryptoKit
import Foundation
import XCTest

@testable import GigaCore
@testable import GigaTranscription

final class TranscriptionServiceTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!
    private var modelsDir: URL!
    private var modelManager: ModelManager!
    private var priority: RecordingPriorityCoordinator!
    private var mockWorkerURL: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaTransServiceTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot.appendingPathComponent("Recordings", isDirectory: true))
        modelsDir = tempRoot.appendingPathComponent("Models", isDirectory: true)
        modelManager = ModelManager(modelsDirectory: modelsDir)
        priority = RecordingPriorityCoordinator()
        try store.ensureRootDirectory()
        try modelManager.ensureModelsDirectory()
        try createDummyInstalledModels()
        mockWorkerURL = try createMockWorkerScript()
    }

    override func tearDownWithError() throws {
        priority.setCaptureActive(false)
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @MainActor
    func testBackgroundQueueCompletesAndSavesTranscript() async throws {
        let record = try createFixtureRecording(title: "Test Meeting")
        let service = TranscriptionService(
            store: store,
            modelManager: modelManager,
            priorityCoordinator: priority,
            workerURLProvider: { [mockWorkerURL] in mockWorkerURL! }
        )

        service.enqueue(
            record: record,
            modelID: AppSettings.defaultWhisperModelID,
            languageMode: .auto,
            strategy: .vadPerChunk
        )

        try await waitUntil { service.state(for: record.id) == .completed }

        let saved = try XCTUnwrap(try store.loadTranscript(for: record.id))
        XCTAssertEqual(saved.detectedLanguages, ["id", "en"])
        XCTAssertEqual(saved.segments.count, 2)
        XCTAssertEqual(try store.load(id: record.id).transcriptPath, "transcript.json")
    }

    @MainActor
    func testCancellationAndRetry() async throws {
        let record = try createFixtureRecording(title: "Cancel & Retry")
        let slowWorker = try createMockWorkerScript(delaySeconds: 1.5, name: "mock_slow.sh")
        let service = TranscriptionService(
            store: store,
            modelManager: modelManager,
            priorityCoordinator: priority,
            workerURLProvider: { slowWorker }
        )

        service.enqueue(
            record: record,
            modelID: AppSettings.defaultWhisperModelID,
            languageMode: .auto,
            strategy: .vadPerChunk
        )

        try await waitUntil {
            if case .transcribing = service.state(for: record.id) { return true }
            return false
        }

        service.cancel(recordingID: record.id)
        XCTAssertEqual(service.state(for: record.id), .cancelled)

        service.retry(recordingID: record.id)
        try await waitUntil(timeoutSeconds: 6.0) { service.state(for: record.id) == .completed }
    }

    @MainActor
    func testDefersWhenRecordingActiveAndAutoResumesAfter() async throws {
        let record = try createFixtureRecording(title: "Deferred For Recording")
        let slowWorker = try createMockWorkerScript(delaySeconds: 1.2, name: "mock_defer.sh")
        let service = TranscriptionService(
            store: store,
            modelManager: modelManager,
            priorityCoordinator: priority,
            workerURLProvider: { slowWorker }
        )

        service.enqueue(
            record: record,
            modelID: AppSettings.defaultWhisperModelID,
            languageMode: .auto,
            strategy: .vadPerChunk
        )

        try await waitUntil {
            if case .transcribing = service.state(for: record.id) { return true }
            return false
        }

        priority.setCaptureActive(true)
        XCTAssertEqual(service.state(for: record.id), .deferredForRecording)

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(service.state(for: record.id), .deferredForRecording)

        priority.setCaptureActive(false)
        try await waitUntil(timeoutSeconds: 6.0) { service.state(for: record.id) == .completed }
    }

    private func createDummyInstalledModels() throws {
        for spec in [ModelCatalog.largeV3TurboQ8_0, ModelCatalog.sileroVADv6_2_0] {
            let url = modelManager.localURL(for: spec)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let fh = try FileHandle(forWritingTo: url)
            try fh.truncate(atOffset: UInt64(spec.expectedBytes))
            try fh.close()
        }
    }

    private func createFixtureRecording(title: String) throws -> RecordingRecord {
        let id = UUID()
        let playbackDir = store.directory(for: id).appendingPathComponent("playback", isDirectory: true)
        try FileManager.default.createDirectory(at: playbackDir, withIntermediateDirectories: true)
        let wavURL = playbackDir.appendingPathComponent("mixed.wav")

        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: wavURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 8_000)!
        buf.frameLength = 8_000
        try file.write(from: buf)

        let record = RecordingRecord(
            id: id,
            title: title,
            durationSeconds: 0.5,
            origin: .recorded,
            status: .ready,
            tracks: RecordingTracks(mixedRelativePath: "playback/mixed.wav", sampleRate: 16_000)
        )
        try store.save(record)
        return record
    }

    private func createMockWorkerScript(delaySeconds: Double = 0.05, name: String = "mock_worker.sh") throws -> URL {
        let scriptURL = tempRoot.appendingPathComponent(name)
        let script = """
        #!/usr/bin/env bash
        trap 'echo "{\\"type\\":\\"cancelled\\"}"; exit 130' TERM INT
        echo '{"type":"started","durationMs":2000,"metal":true,"strategy":"vad_per_chunk"}'
        echo '{"type":"progress","percent":25}'
        sleep \(delaySeconds) &
        wait $!
        echo '{"type":"segment","id":1,"startMs":100,"endMs":900,"language":"id","text":"Halo tim.","avgLogProb":-0.1}'
        echo '{"type":"progress","percent":75}'
        echo '{"type":"segment","id":2,"startMs":1000,"endMs":1900,"language":"en","text":"Everything is ready.","avgLogProb":-0.1}'
        echo '{"type":"progress","percent":100}'
        echo '{"type":"completed","detectedLanguages":["id","en"],"durationMs":2000,"elapsedMs":150}'
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    @MainActor
    private func waitUntil(timeoutSeconds: Double = 4.0, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for expected transcription state.")
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
