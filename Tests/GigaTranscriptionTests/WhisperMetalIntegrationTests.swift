import AVFoundation
import Foundation
import XCTest

@testable import GigaCore
@testable import GigaTranscription

final class WhisperMetalIntegrationTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaWhisperE2E-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot.appendingPathComponent("Recordings", isDirectory: true))
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    @MainActor
    func testRealOfflineMetalTranscriptionAndExports() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GIGA_RUN_WHISPER_E2E"] == "1",
            "Set GIGA_RUN_WHISPER_E2E=1 to run end-to-end Metal Whisper transcription."
        )

        let modelManager = ModelManager()
        XCTAssertTrue(modelManager.isInstalled(ModelCatalog.largeV3TurboQ8_0), "Default Q8_0 model must be installed locally.")
        XCTAssertTrue(modelManager.isInstalled(ModelCatalog.sileroVADv6_2_0), "Silero VAD model must be installed locally.")

        let service = TranscriptionService(store: store, modelManager: modelManager)

        // Generate real mixed English + Indonesian speech into a simulated 48 kHz M4A Giga recording.
        let recID = UUID()
        let playbackDir = store.directory(for: recID).appendingPathComponent("playback", isDirectory: true)
        try FileManager.default.createDirectory(at: playbackDir, withIntermediateDirectories: true)
        let mixedM4A = playbackDir.appendingPathComponent("mixed.m4a")
        try synthesizeBilingualSpeech(toM4A: mixedM4A)

        let record = RecordingRecord(
            id: recID,
            title: "Offline Metal E2E",
            durationSeconds: 12.0,
            origin: .recorded,
            status: .ready,
            tracks: RecordingTracks(mixedRelativePath: "playback/mixed.m4a", sampleRate: 48_000)
        )
        try store.save(record)

        service.enqueue(
            record: record,
            modelID: AppSettings.defaultWhisperModelID,
            languageMode: .auto,
            strategy: .vadPerChunk
        )

        let deadline = Date().addingTimeInterval(60)
        while service.state(for: recID).isInFlight {
            if Date() > deadline {
                XCTFail("Timed out waiting for real Metal transcription")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        XCTAssertEqual(service.state(for: recID), .completed)
        let doc = try XCTUnwrap(try store.loadTranscript(for: recID))
        XCTAssertFalse(doc.segments.isEmpty)

        let fullText = doc.segments.map(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(fullText.contains("release") || fullText.contains("meeting"), "Expected English keywords in: \(fullText)")
        XCTAssertTrue(fullText.contains("rapat") || fullText.contains("selamat") || fullText.contains("proyek"), "Expected Indonesian keywords in: \(fullText)")

        for format in TranscriptExportFormat.allCases {
            let exportURL = tempRoot.appendingPathComponent("e2e.\(format.fileExtension)")
            try TranscriptExporter.export(doc, format: format, to: exportURL)
            let data = try Data(contentsOf: exportURL)
            XCTAssertFalse(data.isEmpty)
        }
    }

    private func synthesizeBilingualSpeech(toM4A outputURL: URL) throws {
        let aiff1 = tempRoot.appendingPathComponent("en.aiff")
        let aiff2 = tempRoot.appendingPathComponent("id.aiff")
        let wav1 = tempRoot.appendingPathComponent("en.wav")
        let wav2 = tempRoot.appendingPathComponent("id.wav")
        let sil = tempRoot.appendingPathComponent("sil.wav")

        try runTool("/usr/bin/say", ["-v", "Eddy (English (US))", "-o", aiff1.path, "Hello team, our meeting today covers the offline release schedule."])
        try runTool("/usr/bin/say", ["-v", "Damayanti", "-o", aiff2.path, "Selamat pagi, rapat hari ini membahas progres proyek rekaman audio."])

        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        try runTool(ffmpeg, ["-y", "-loglevel", "error", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "0.8", "-c:a", "pcm_s16le", sil.path])
        try runTool(ffmpeg, ["-y", "-loglevel", "error", "-i", aiff1.path, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", wav1.path])
        try runTool(ffmpeg, ["-y", "-loglevel", "error", "-i", aiff2.path, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", wav2.path])
        try runTool(ffmpeg, [
            "-y", "-loglevel", "error",
            "-i", wav1.path, "-i", sil.path, "-i", wav2.path,
            "-filter_complex", "[0:a][1:a][2:a]concat=n=3:v=0:a=1",
            "-c:a", "aac", "-b:a", "128k", outputURL.path,
        ])
    }

    private func runTool(_ path: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw NSError(domain: "E2EFixture", code: Int(proc.terminationStatus))
        }
    }
}
