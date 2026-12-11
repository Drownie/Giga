import AVFoundation
import Foundation
import XCTest

@testable import GigaCapture
@testable import GigaCore

final class ThreeHourSyntheticSoakTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaSoakTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot)
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testContinuousThreeHourPipelineWhenEnabled() throws {
        let runFullThreeHours = ProcessInfo.processInfo.environment["GIGA_RUN_3H_SOAK"] == "1"
        let totalSeconds = runFullThreeHours ? 10_800 : 120 // 3 hours when flagged; 2 min fast smoke otherwise
        let segmentSeconds = 60

        let id = UUID()
        let bundleDir = store.directory(for: id)
        let micStaging = bundleDir.appendingPathComponent("staging/mic", isDirectory: true)
        let sysStaging = bundleDir.appendingPathComponent("staging/system", isDirectory: true)
        let timeline = RecordingTimeline(startHostTime: HostClock.now)

        let micWriter = try CrashSafeSegmentWriter(
            track: .microphone,
            directory: micStaging,
            sampleRate: 48_000,
            channels: 1,
            segmentDurationSeconds: segmentSeconds,
            timeline: timeline
        )
        let sysWriter = try CrashSafeSegmentWriter(
            track: .systemAudio,
            directory: sysStaging,
            sampleRate: 48_000,
            channels: 2,
            segmentDurationSeconds: segmentSeconds,
            timeline: timeline
        )

        // Stream 10-second chunks of 48 kHz Int16 PCM until reaching target totalSeconds.
        let chunkSec = 10
        let micChunkFrames = Int64(48_000 * chunkSec)
        let sysChunkFrames = Int64(48_000 * chunkSec)
        let micChunkData = Data(count: Int(micChunkFrames) * 1 * 2)
        let sysChunkData = Data(count: Int(sysChunkFrames) * 2 * 2)

        for _ in stride(from: 0, to: totalSeconds, by: chunkSec) {
            micWriter.appendPreformattedInt16(micChunkData, frameCount: micChunkFrames)
            sysWriter.appendPreformattedInt16(sysChunkData, frameCount: sysChunkFrames)
        }

        let micSummary = micWriter.finish(atTimelineSeconds: Double(totalSeconds))
        let sysSummary = sysWriter.finish(atTimelineSeconds: Double(totalSeconds))

        let expectedSegments = totalSeconds / segmentSeconds
        XCTAssertEqual(micSummary.segmentCount, expectedSegments)
        XCTAssertEqual(sysSummary.segmentCount, expectedSegments)
        XCTAssertEqual(micSummary.writeErrors, 0)
        XCTAssertEqual(sysSummary.writeErrors, 0)

        let manifest = SessionManifest(
            recordingId: id,
            title: runFullThreeHours ? "3-Hour Soak Test" : "2-Minute Soak Smoke",
            startedAt: Date(),
            state: .finalizing,
            micRecorded: true,
            systemRecorded: true
        )

        let finalizer = TrackFinalizer(store: store)
        let record = try finalizer.finalize(
            bundleDirectory: bundleDir,
            manifest: manifest,
            diagnostics: CaptureDiagnostics(),
            wasRecovered: false
        )

        XCTAssertEqual(record.status, .ready)
        XCTAssertEqual(record.durationSeconds, Double(totalSeconds), accuracy: 2.0)

        let mixURL = try XCTUnwrap(store.fileURL(for: id, relativePath: record.tracks.mixedRelativePath))
        let mixFile = try AVAudioFile(forReading: mixURL)
        let decodedDuration = Double(mixFile.length) / mixFile.fileFormat.sampleRate
        XCTAssertEqual(decodedDuration, Double(totalSeconds), accuracy: 2.0)
    }
}
