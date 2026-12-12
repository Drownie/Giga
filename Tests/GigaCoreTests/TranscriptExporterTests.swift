import Foundation
import XCTest

@testable import GigaCore

final class TranscriptExporterTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaTranscriptTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot)
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testSchemaRoundTripAndExports() throws {
        let recID = UUID()
        let record = RecordingRecord(
            id: recID,
            title: "Bilingual Sync",
            origin: .recorded,
            status: .ready
        )
        try store.save(record)

        let doc = TranscriptDocument(
            recordingId: recID,
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            modelId: AppSettings.defaultWhisperModelID,
            languageMode: .auto,
            strategy: .vadPerChunk,
            detectedLanguages: ["id", "en"],
            durationMs: 3_720_500,
            processingElapsedMs: 4_200,
            segments: [
                TranscriptSegment(
                    id: 1,
                    startMs: 1_240,
                    endMs: 5_890,
                    language: "id",
                    text: "Selamat pagi, mari kita bahas progres rilis.",
                    avgLogProb: -0.18
                ),
                TranscriptSegment(
                    id: 2,
                    startMs: 3_661_050,
                    endMs: 3_661_050,
                    language: "en",
                    text: "Please finalize the offline export check.",
                    avgLogProb: -0.12
                ),
            ]
        )

        let updated = try store.saveTranscript(doc)
        XCTAssertEqual(updated.transcriptPath, "transcript.json")
        let loaded = try store.loadTranscript(for: recID)
        XCTAssertEqual(loaded, doc)

        let txt = TranscriptExporter.exportTXT(doc)
        XCTAssertEqual(
            txt,
            "[00:00:01] Selamat pagi, mari kita bahas progres rilis.\n" +
            "[01:01:01] Please finalize the offline export check.\n"
        )

        let srt = TranscriptExporter.exportSRT(doc)
        XCTAssertEqual(
            srt,
            "1\n00:00:01,240 --> 00:00:05,890\nSelamat pagi, mari kita bahas progres rilis.\n\n" +
            "2\n01:01:01,050 --> 01:01:01,051\nPlease finalize the offline export check.\n"
        )

        let jsonURL = tempRoot.appendingPathComponent("out.json")
        try TranscriptExporter.export(doc, format: .json, to: jsonURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TranscriptDocument.self, from: Data(contentsOf: jsonURL))
        XCTAssertEqual(decoded, doc)
    }

    func testBackwardCompatibleM1SettingsDecoding() throws {
        let m1JSON = """
        {
          "isRecordingUtilityEnabled": false,
          "startStopShortcut": { "keyCode": 12, "modifiers": 6144, "displayString": "⌃⌥Q" },
          "pauseResumeShortcut": { "keyCode": 35, "modifiers": 6144, "displayString": "⌃⌥P" },
          "captureMicrophone": true,
          "captureSystemAudio": false
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(m1JSON.utf8))
        XCTAssertFalse(decoded.isRecordingUtilityEnabled)
        XCTAssertEqual(decoded.startStopShortcut.displayString, "⌃⌥Q")
        XCTAssertFalse(decoded.captureSystemAudio)
        XCTAssertEqual(decoded.selectedWhisperModelID, AppSettings.defaultWhisperModelID)
        XCTAssertEqual(decoded.transcriptionLanguageMode, .auto)
        XCTAssertEqual(decoded.transcriptionStrategy, .vadPerChunk)
    }
}
