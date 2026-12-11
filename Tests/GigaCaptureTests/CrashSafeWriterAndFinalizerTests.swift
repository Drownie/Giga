import AVFoundation
import Foundation
import XCTest

@testable import GigaCapture
@testable import GigaCore

final class CrashSafeWriterAndFinalizerTests: XCTestCase {
    private var tempRoot: URL!
    private var store: RecordingStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GigaCaptureTests-\(UUID().uuidString)", isDirectory: true)
        store = RecordingStore(rootDirectory: tempRoot)
        try store.ensureRootDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testSegmentRotationAndPauseResumeAlignment() throws {
        let id = UUID()
        let bundleDir = store.directory(for: id)
        let micStaging = bundleDir.appendingPathComponent("staging/mic", isDirectory: true)
        let sysStaging = bundleDir.appendingPathComponent("staging/system", isDirectory: true)

        let startTick: UInt64 = 10_000_000_000
        let timeline = RecordingTimeline(startHostTime: startTick)

        let micWriter = try CrashSafeSegmentWriter(
            track: .microphone,
            directory: micStaging,
            sampleRate: 48_000,
            channels: 1,
            segmentDurationSeconds: 1,
            timeline: timeline
        )
        let sysWriter = try CrashSafeSegmentWriter(
            track: .systemAudio,
            directory: sysStaging,
            sampleRate: 48_000,
            channels: 2,
            segmentDurationSeconds: 1,
            timeline: timeline
        )

        let micFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let sysFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!

        // 1.2s of audio before pause (crosses 1s segment boundary -> >= 2 segments)
        for step in 0..<60 {
            let offsetSec = Double(step) * 0.02
            let host = startTick + HostClock.ticks(forSeconds: offsetSec)
            micWriter.append(makeToneBuffer(format: micFmt, frames: 960, freq: 440), hostTime: host)
            sysWriter.append(makeToneBuffer(format: sysFmt, frames: 960, freq: 880), hostTime: host)
        }

        // Pause for 5 simulated seconds
        let pauseTick = startTick + HostClock.ticks(forSeconds: 1.2)
        timeline.pause(at: pauseTick)
        let pauseTimelineSec = timeline.effectiveSeconds(at: pauseTick)
        micWriter.pause(atTimelineSeconds: pauseTimelineSec)
        sysWriter.pause(atTimelineSeconds: pauseTimelineSec)

        let resumeTick = pauseTick + HostClock.ticks(forSeconds: 5.0)
        timeline.resume(at: resumeTick)
        let resumeTimelineSec = timeline.effectiveSeconds(at: resumeTick)
        micWriter.resume(atTimelineSeconds: resumeTimelineSec)
        sysWriter.resume(atTimelineSeconds: resumeTimelineSec)

        // Write 1.0s more after resume
        for step in 0..<50 {
            let offsetSec = Double(step) * 0.02
            let host = resumeTick + HostClock.ticks(forSeconds: offsetSec)
            micWriter.append(makeToneBuffer(format: micFmt, frames: 960, freq: 440), hostTime: host)
            sysWriter.append(makeToneBuffer(format: sysFmt, frames: 960, freq: 880), hostTime: host)
        }

        let stopTick = resumeTick + HostClock.ticks(forSeconds: 1.0)
        let totalActiveSec = timeline.effectiveSeconds(at: stopTick)
        let micSummary = micWriter.finish(atTimelineSeconds: totalActiveSec)
        let sysSummary = sysWriter.finish(atTimelineSeconds: totalActiveSec)

        XCTAssertGreaterThanOrEqual(micSummary.segmentCount, 2)
        XCTAssertGreaterThanOrEqual(sysSummary.segmentCount, 2)

        let manifest = SessionManifest(
            recordingId: id,
            title: "Pause Alignment Test",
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
        XCTAssertEqual(record.durationSeconds, 2.2, accuracy: 0.15)

        let micURL = try XCTUnwrap(store.fileURL(for: id, relativePath: record.tracks.microphoneRelativePath))
        let sysURL = try XCTUnwrap(store.fileURL(for: id, relativePath: record.tracks.systemRelativePath))
        let mixURL = try XCTUnwrap(store.fileURL(for: id, relativePath: record.tracks.mixedRelativePath))

        let micDur = try audioDuration(of: micURL)
        let sysDur = try audioDuration(of: sysURL)
        let mixDur = try audioDuration(of: mixURL)

        XCTAssertEqual(micDur, 2.2, accuracy: 0.15)
        XCTAssertEqual(sysDur, 2.2, accuracy: 0.15)
        XCTAssertEqual(mixDur, 2.2, accuracy: 0.15)
        XCTAssertEqual(abs(micDur - sysDur), 0, accuracy: 0.05)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundleDir.appendingPathComponent("staging").path))
    }

    func testDroppedBufferAndWriteErrorAreReported() throws {
        let id = UUID()
        let micStaging = store.directory(for: id).appendingPathComponent("staging/mic", isDirectory: true)
        let timeline = RecordingTimeline(startHostTime: HostClock.now)

        let eventRecorder = HealthEventRecorder()

        let failingWriter = try CrashSafeSegmentWriter(
            track: .microphone,
            directory: micStaging,
            sampleRate: 48_000,
            channels: 1,
            segmentDurationSeconds: 60,
            timeline: timeline,
            writeHandler: { _, _, _ in
                errno = ENOSPC
                return -1
            }
        )
        failingWriter.onHealthEvent = { event in
            eventRecorder.append(event)
        }

        let micFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        failingWriter.append(makeToneBuffer(format: micFmt, frames: 960, freq: 440), hostTime: HostClock.now)
        let summary = failingWriter.finish(atTimelineSeconds: 0.02)

        XCTAssertGreaterThan(summary.writeErrors, 0)
        XCTAssertGreaterThan(summary.droppedBuffers, 0)
        XCTAssertGreaterThan(summary.droppedFrames, 0)

        let capturedEvents = eventRecorder.snapshot()
        XCTAssertTrue(capturedEvents.contains {
            if case .writeError = $0.kind { return true }
            return false
        })
    }

    func testCrashRecoveryRecoversUnfinalizedStagingSegments() throws {
        let id = UUID()
        let bundleDir = store.directory(for: id)
        let micStaging = bundleDir.appendingPathComponent("staging/mic", isDirectory: true)
        let sysStaging = bundleDir.appendingPathComponent("staging/system", isDirectory: true)
        try FileManager.default.createDirectory(at: micStaging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sysStaging, withIntermediateDirectories: true)

        let manifest = SessionManifest(
            recordingId: id,
            title: "Crashed Call",
            startedAt: Date(),
            state: .recording,
            micRecorded: true,
            systemRecorded: true
        )
        try store.saveSessionManifest(manifest)

        // Write 1s of raw 48 kHz Int16 PCM directly as if process received SIGKILL mid-session.
        let oneSecMic = Data(count: 48_000 * 1 * 2)
        let oneSecSys = Data(count: 48_000 * 2 * 2)
        try oneSecMic.write(to: micStaging.appendingPathComponent("seg_0001.pcm"))
        try oneSecSys.write(to: sysStaging.appendingPathComponent("seg_0001.pcm"))

        let recovery = CrashRecoveryService(store: store)
        let report = try recovery.recoverPendingRecordings()

        XCTAssertEqual(report.recoveredRecordIds, [id])
        XCTAssertTrue(report.failedRecordIds.isEmpty)

        let recovered = try store.load(id: id)
        XCTAssertTrue(recovered.wasRecovered)
        XCTAssertEqual(recovered.status, .ready)
        XCTAssertEqual(recovered.durationSeconds, 1.0, accuracy: 0.1)
        XCTAssertNotNil(store.fileURL(for: id, relativePath: recovered.tracks.mixedRelativePath))
    }

    func testStagingPreservedOnFinalizationFailureAndRetrySucceeds() throws {
        let id = UUID()
        let bundleDir = store.directory(for: id)
        let micStaging = bundleDir.appendingPathComponent("staging/mic", isDirectory: true)
        try FileManager.default.createDirectory(at: micStaging, withIntermediateDirectories: true)

        let manifest = SessionManifest(
            recordingId: id,
            title: "Recoverable After Failure",
            startedAt: Date(),
            state: .finalizing,
            micRecorded: true,
            systemRecorded: false
        )
        try store.saveSessionManifest(manifest)
        let segURL = micStaging.appendingPathComponent("seg_0001.pcm")
        try Data(count: 48_000 * 2).write(to: segURL)

        let failingFinalizer = TrackFinalizer(store: store) { stage in
            if stage == "encode_mixed" {
                throw TrackFinalizationError.injectedFailure("Simulated encoding error")
            }
        }

        XCTAssertThrowsError(
            try failingFinalizer.finalize(
                bundleDirectory: bundleDir,
                manifest: manifest,
                diagnostics: CaptureDiagnostics(),
                wasRecovered: false
            )
        )

        // Staging PCM + session.json must remain intact, partial outputs cleaned up, status = .finalizationFailed
        XCTAssertTrue(FileManager.default.fileExists(atPath: segURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.sessionManifestURL(for: id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundleDir.appendingPathComponent("tracks/microphone.m4a").path))

        let failedRecord = try store.load(id: id)
        XCTAssertEqual(failedRecord.status, .finalizationFailed)

        // Retry with healthy recovery service succeeds cleanly
        let recovery = CrashRecoveryService(store: store)
        let retried = try recovery.retryFinalization(for: id)
        XCTAssertEqual(retried.status, .ready)
        XCTAssertFalse(FileManager.default.fileExists(atPath: segURL.path))
    }

    private func makeToneBuffer(format: AVAudioFormat, frames: AVAudioFrameCount, freq: Float) -> AVAudioPCMBuffer {
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buf.frameLength = frames
        for ch in 0..<Int(format.channelCount) {
            let ptr = buf.floatChannelData![ch]
            for i in 0..<Int(frames) {
                ptr[i] = sinf(2 * .pi * freq * Float(i) / Float(format.sampleRate)) * 0.2
            }
        }
        return buf
    }

    private func audioDuration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }
}

private final class HealthEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [CaptureHealthEvent] = []

    func append(_ event: CaptureHealthEvent) {
        lock.withLock { events.append(event) }
    }

    func snapshot() -> [CaptureHealthEvent] {
        lock.withLock { events }
    }
}
