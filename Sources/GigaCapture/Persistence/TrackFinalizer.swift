import Accelerate
import AVFoundation
import Foundation

import GigaCore

public enum TrackFinalizationError: LocalizedError {
    case noRecordedAudio
    case audioFormatCreationFailed
    case outputVerificationFailed(String)
    case injectedFailure(String)

    public var errorDescription: String? {
        switch self {
        case .noRecordedAudio:
            return "No captured audio segments were found to finalize."
        case .audioFormatCreationFailed:
            return "Could not configure 48 kHz AAC encoding format."
        case .outputVerificationFailed(let path):
            return "Finalized audio failed verification: \(path)"
        case .injectedFailure(let message):
            return message
        }
    }
}

public final class TrackFinalizer: Sendable {
    public typealias FaultHook = @Sendable (_ stage: String) throws -> Void

    private static let chunkFrames = 65_536
    private let store: RecordingStore
    private let faultHook: FaultHook?

    public init(store: RecordingStore, faultHook: FaultHook? = nil) {
        self.store = store
        self.faultHook = faultHook
    }

    @discardableResult
    public func finalize(
        bundleDirectory: URL,
        manifest: SessionManifest,
        diagnostics: CaptureDiagnostics,
        wasRecovered: Bool
    ) throws -> RecordingRecord {
        let fm = FileManager.default
        let stagingDir = bundleDirectory.appendingPathComponent("staging", isDirectory: true)
        let micSegments = sortedSegments(in: stagingDir.appendingPathComponent("mic", isDirectory: true))
        let sysSegments = sortedSegments(in: stagingDir.appendingPathComponent("system", isDirectory: true))

        guard !micSegments.isEmpty || !sysSegments.isEmpty else {
            throw TrackFinalizationError.noRecordedAudio
        }

        let tracksDir = bundleDirectory.appendingPathComponent("tracks", isDirectory: true)
        let playbackDir = bundleDirectory.appendingPathComponent("playback", isDirectory: true)
        try fm.createDirectory(at: tracksDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: playbackDir, withIntermediateDirectories: true)

        let micOut = tracksDir.appendingPathComponent("microphone.m4a")
        let sysOut = tracksDir.appendingPathComponent("system.m4a")
        let mixedOut = playbackDir.appendingPathComponent("mixed.m4a")

        var createdOutputs: [URL] = []
        if !micSegments.isEmpty { createdOutputs.append(micOut) }
        if !sysSegments.isEmpty { createdOutputs.append(sysOut) }
        createdOutputs.append(mixedOut)

        let results = FinalizeResultsBox()
        let group = DispatchGroup()
        let encodeQueue = DispatchQueue(
            label: "com.giga.finalizer.encode",
            qos: .userInitiated,
            attributes: .concurrent
        )

        do {
            if !micSegments.isEmpty {
                try faultHook?("encode_microphone")
            }
            if !sysSegments.isEmpty {
                try faultHook?("encode_system")
            }
            try faultHook?("encode_mixed")

            if !micSegments.isEmpty {
                group.enter()
                encodeQueue.async {
                    defer { group.leave() }
                    do {
                        let dur = try self.encodeTrack(
                            segments: micSegments,
                            channels: manifest.micChannels,
                            sampleRate: Double(manifest.sampleRate),
                            bitRate: 96_000,
                            to: micOut
                        )
                        results.setMic(duration: dur, relativePath: "tracks/microphone.m4a")
                    } catch {
                        results.recordError(error)
                    }
                }
            }

            if !sysSegments.isEmpty {
                group.enter()
                encodeQueue.async {
                    defer { group.leave() }
                    do {
                        let dur = try self.encodeTrack(
                            segments: sysSegments,
                            channels: manifest.systemChannels,
                            sampleRate: Double(manifest.sampleRate),
                            bitRate: 128_000,
                            to: sysOut
                        )
                        results.setSys(duration: dur, relativePath: "tracks/system.m4a")
                    } catch {
                        results.recordError(error)
                    }
                }
            }

            group.enter()
            encodeQueue.async {
                defer { group.leave() }
                do {
                    let dur = try self.encodeMixed(
                        micSegments: micSegments,
                        micChannels: manifest.micChannels,
                        sysSegments: sysSegments,
                        sysChannels: manifest.systemChannels,
                        sampleRate: Double(manifest.sampleRate),
                        to: mixedOut
                    )
                    results.setMixed(duration: dur)
                } catch {
                    results.recordError(error)
                }
            }

            group.wait()
            if let firstError = results.firstError {
                throw firstError
            }

            for outputURL in createdOutputs {
                try verifyAudioFile(at: outputURL)
            }

            let snapshot = results.snapshot()
            let duration = max(snapshot.mixedDuration, max(snapshot.micDuration, snapshot.sysDuration))
            var updatedDiagnostics = diagnostics
            if wasRecovered {
                updatedDiagnostics.warnings.append(
                    RecordingWarning(
                        source: "recovery",
                        code: "crash_recovered",
                        message: "Recovered audio after unexpected application termination."
                    )
                )
            }

            var record = RecordingRecord(
                id: manifest.recordingId,
                title: manifest.title,
                createdAt: manifest.startedAt,
                updatedAt: Date(),
                durationSeconds: duration,
                origin: .recorded,
                status: .ready,
                wasRecovered: wasRecovered,
                totalSizeBytes: 0,
                tracks: RecordingTracks(
                    microphoneRelativePath: snapshot.micRelPath,
                    systemRelativePath: snapshot.sysRelPath,
                    mixedRelativePath: "playback/mixed.m4a",
                    originalRelativePath: nil,
                    sampleRate: manifest.sampleRate,
                    formatDescription: "48 kHz AAC (.m4a)"
                ),
                diagnostics: updatedDiagnostics,
                lastError: nil
            )
            try faultHook?("commit_manifest")
            try store.save(record)

            // Only delete crash-recovery staging after all AAC outputs verify and recording.json commits.
            try? fm.removeItem(at: stagingDir)
            try? fm.removeItem(at: bundleDirectory.appendingPathComponent("session.json"))

            record.totalSizeBytes = store.computeBundleSize(for: record.id)
            try store.save(record)
            return record
        } catch {
            // Preserve staging/ and session.json on failure so the recording remains recoverable.
            for output in createdOutputs {
                try? fm.removeItem(at: output)
            }
            let failedRecord = RecordingRecord(
                id: manifest.recordingId,
                title: manifest.title,
                createdAt: manifest.startedAt,
                updatedAt: Date(),
                durationSeconds: estimatedDurationSeconds(
                    micSegments: micSegments,
                    micChannels: manifest.micChannels,
                    sysSegments: sysSegments,
                    sysChannels: manifest.systemChannels,
                    sampleRate: manifest.sampleRate
                ),
                origin: .recorded,
                status: .finalizationFailed,
                wasRecovered: wasRecovered,
                totalSizeBytes: store.computeBundleSize(for: manifest.recordingId),
                tracks: RecordingTracks(
                    sampleRate: manifest.sampleRate,
                    formatDescription: "Recoverable PCM Staging (Finalization Pending)"
                ),
                diagnostics: diagnostics,
                lastError: error.localizedDescription
            )
            try? store.save(failedRecord)
            throw error
        }
    }

    private func sortedSegments(in directory: URL) -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "pcm" && fileByteSize($0) > 0 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func fileByteSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private func encodeTrack(
        segments: [URL],
        channels: Int,
        sampleRate: Double,
        bitRate: Int,
        to destination: URL
    ) throws -> Double {
        try? FileManager.default.removeItem(at: destination)
        guard let int16Format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: true
        ) else {
            throw TrackFinalizationError.audioFormatCreationFailed
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitRate,
        ]
        let outFile = try AVAudioFile(
            forWriting: destination,
            settings: settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: int16Format,
            frameCapacity: AVAudioFrameCount(Self.chunkFrames)
        ),
              let dstBase = buffer.int16ChannelData?[0] else {
            throw TrackFinalizationError.audioFormatCreationFailed
        }

        let reader = SegmentPCMReader(segmentURLs: segments, channels: channels)
        var totalFrames: Int64 = 0

        while true {
            let readFrames = try reader.readRawInt16Frames(maxFrames: Self.chunkFrames, into: dstBase)
            guard readFrames > 0 else { break }
            buffer.frameLength = AVAudioFrameCount(readFrames)
            try outFile.write(from: buffer)
            totalFrames += Int64(readFrames)
        }
        return Double(totalFrames) / sampleRate
    }

    private func encodeMixed(
        micSegments: [URL],
        micChannels: Int,
        sysSegments: [URL],
        sysChannels: Int,
        sampleRate: Double,
        to destination: URL
    ) throws -> Double {
        if micSegments.isEmpty {
            return try encodeTrack(
                segments: sysSegments,
                channels: sysChannels,
                sampleRate: sampleRate,
                bitRate: 128_000,
                to: destination
            )
        }
        if sysSegments.isEmpty {
            return try encodeTrack(
                segments: micSegments,
                channels: micChannels,
                sampleRate: sampleRate,
                bitRate: 96_000,
                to: destination
            )
        }

        try? FileManager.default.removeItem(at: destination)
        guard let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ),
              let outBuf = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: AVAudioFrameCount(Self.chunkFrames)),
              let outData = outBuf.floatChannelData else {
            throw TrackFinalizationError.audioFormatCreationFailed
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let outFile = try AVAudioFile(
            forWriting: destination,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let micReader = SegmentPCMReader(segmentURLs: micSegments, channels: micChannels)
        let sysReader = SegmentPCMReader(segmentURLs: sysSegments, channels: sysChannels)

        var micInt16 = [Int16](repeating: 0, count: Self.chunkFrames * micChannels)
        var sysInt16 = [Int16](repeating: 0, count: Self.chunkFrames * sysChannels)
        var micFloat = [Float](repeating: 0, count: Self.chunkFrames)
        var sysLeft = [Float](repeating: 0, count: Self.chunkFrames)
        var sysRight = [Float](repeating: 0, count: Self.chunkFrames)

        var scale = 1.0 / Float(Int16.max)
        var gain = 1.0 / Float(2.0).squareRoot()
        var totalFrames: Int64 = 0

        while true {
            let micCount = try micInt16.withUnsafeMutableBufferPointer { buf in
                try micReader.readRawInt16Frames(maxFrames: Self.chunkFrames, into: buf.baseAddress!)
            }
            let sysCount = try sysInt16.withUnsafeMutableBufferPointer { buf in
                try sysReader.readRawInt16Frames(maxFrames: Self.chunkFrames, into: buf.baseAddress!)
            }

            let frames = max(micCount, sysCount)
            guard frames > 0 else { break }

            convertTrackChunk(
                micInt16: micInt16,
                micCount: micCount,
                micChannels: micChannels,
                sysInt16: sysInt16,
                sysCount: sysCount,
                sysChannels: sysChannels,
                frames: frames,
                scale: &scale,
                micFloat: &micFloat,
                sysLeft: &sysLeft,
                sysRight: &sysRight
            )

            let leftOut = outData[0]
            let rightOut = outData[1]
            let frameLength = vDSP_Length(frames)

            vDSP_vadd(micFloat, 1, sysLeft, 1, leftOut, 1, frameLength)
            vDSP_vadd(micFloat, 1, sysRight, 1, rightOut, 1, frameLength)
            vDSP_vsmul(leftOut, 1, &gain, leftOut, 1, frameLength)
            vDSP_vsmul(rightOut, 1, &gain, rightOut, 1, frameLength)

            softClipBuffer(leftOut, count: frames)
            softClipBuffer(rightOut, count: frames)

            outBuf.frameLength = AVAudioFrameCount(frames)
            try outFile.write(from: outBuf)
            totalFrames += Int64(frames)
        }

        return Double(totalFrames) / sampleRate
    }

    private func convertTrackChunk(
        micInt16: [Int16],
        micCount: Int,
        micChannels: Int,
        sysInt16: [Int16],
        sysCount: Int,
        sysChannels: Int,
        frames: Int,
        scale: inout Float,
        micFloat: inout [Float],
        sysLeft: inout [Float],
        sysRight: inout [Float]
    ) {
        if micCount > 0 {
            micInt16.withUnsafeBufferPointer { src in
                micFloat.withUnsafeMutableBufferPointer { dst in
                    vDSP_vflt16(src.baseAddress!, vDSP_Stride(micChannels), dst.baseAddress!, 1, vDSP_Length(micCount))
                    vDSP_vsmul(dst.baseAddress!, 1, &scale, dst.baseAddress!, 1, vDSP_Length(micCount))
                }
            }
        }
        if micCount < frames {
            micFloat.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: micCount).update(repeating: 0, count: frames - micCount)
            }
        }

        if sysCount > 0 {
            sysInt16.withUnsafeBufferPointer { src in
                let base = src.baseAddress!
                sysLeft.withUnsafeMutableBufferPointer { lDst in
                    vDSP_vflt16(base, vDSP_Stride(sysChannels), lDst.baseAddress!, 1, vDSP_Length(sysCount))
                    vDSP_vsmul(lDst.baseAddress!, 1, &scale, lDst.baseAddress!, 1, vDSP_Length(sysCount))
                }
                sysRight.withUnsafeMutableBufferPointer { rDst in
                    let rOffset = sysChannels > 1 ? 1 : 0
                    vDSP_vflt16(base.advanced(by: rOffset), vDSP_Stride(sysChannels), rDst.baseAddress!, 1, vDSP_Length(sysCount))
                    vDSP_vsmul(rDst.baseAddress!, 1, &scale, rDst.baseAddress!, 1, vDSP_Length(sysCount))
                }
            }
        }
        if sysCount < frames {
            sysLeft.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: sysCount).update(repeating: 0, count: frames - sysCount)
            }
            sysRight.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: sysCount).update(repeating: 0, count: frames - sysCount)
            }
        }
    }

    private func softClipBuffer(_ ptr: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            let sample = ptr[i]
            if abs(sample) >= 0.9 {
                ptr[i] = tanh(sample)
            }
        }
    }

    private func verifyAudioFile(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TrackFinalizationError.outputVerificationFailed(url.lastPathComponent)
        }
        let checkFile = try AVAudioFile(forReading: url)
        guard checkFile.length > 0 else {
            throw TrackFinalizationError.outputVerificationFailed(url.lastPathComponent)
        }
    }

    private func estimatedDurationSeconds(
        micSegments: [URL],
        micChannels: Int,
        sysSegments: [URL],
        sysChannels: Int,
        sampleRate: Int
    ) -> Double {
        let micBytes = micSegments.reduce(Int64(0)) { $0 + fileByteSize($1) }
        let sysBytes = sysSegments.reduce(Int64(0)) { $0 + fileByteSize($1) }
        let micFrames = Double(micBytes) / Double(max(1, micChannels * 2))
        let sysFrames = Double(sysBytes) / Double(max(1, sysChannels * 2))
        return max(micFrames, sysFrames) / Double(max(1, sampleRate))
    }
}

private final class FinalizeResultsBox: @unchecked Sendable {
    struct Snapshot {
        let micDuration: Double
        let sysDuration: Double
        let mixedDuration: Double
        let micRelPath: String?
        let sysRelPath: String?
    }

    private let lock = NSLock()
    private var micDuration = 0.0
    private var sysDuration = 0.0
    private var mixedDuration = 0.0
    private var micRelPath: String?
    private var sysRelPath: String?
    private var capturedError: Error?

    var firstError: Error? {
        lock.withLock { capturedError }
    }

    func setMic(duration: Double, relativePath: String) {
        lock.withLock {
            micDuration = duration
            micRelPath = relativePath
        }
    }

    func setSys(duration: Double, relativePath: String) {
        lock.withLock {
            sysDuration = duration
            sysRelPath = relativePath
        }
    }

    func setMixed(duration: Double) {
        lock.withLock {
            mixedDuration = duration
        }
    }

    func recordError(_ error: Error) {
        lock.withLock {
            if capturedError == nil {
                capturedError = error
            }
        }
    }

    func snapshot() -> Snapshot {
        lock.withLock {
            Snapshot(
                micDuration: micDuration,
                sysDuration: sysDuration,
                mixedDuration: mixedDuration,
                micRelPath: micRelPath,
                sysRelPath: sysRelPath
            )
        }
    }
}

private final class SegmentPCMReader {
    private let urls: [URL]
    private let channels: Int
    private let bytesPerFrame: Int
    private var currentIndex = 0
    private var currentHandle: FileHandle?
    private var remainder = Data()

    init(segmentURLs: [URL], channels: Int) {
        self.urls = segmentURLs
        self.channels = channels
        self.bytesPerFrame = channels * MemoryLayout<Int16>.size
    }

    deinit {
        try? currentHandle?.close()
    }

    func readRawInt16Frames(maxFrames: Int, into dst: UnsafeMutablePointer<Int16>) throws -> Int {
        var framesFilled = 0
        let dstBytes = UnsafeMutableRawPointer(dst)

        while framesFilled < maxFrames {
            if currentHandle == nil {
                guard currentIndex < urls.count else { break }
                currentHandle = try FileHandle(forReadingFrom: urls[currentIndex])
                remainder.removeAll(keepingCapacity: true)
            }

            let framesNeeded = maxFrames - framesFilled
            let bytesNeeded = max(0, framesNeeded * bytesPerFrame - remainder.count)
            let chunk = bytesNeeded > 0 ? (try currentHandle?.read(upToCount: bytesNeeded) ?? Data()) : Data()

            if chunk.isEmpty && remainder.count < bytesPerFrame {
                try? currentHandle?.close()
                currentHandle = nil
                currentIndex += 1
                remainder.removeAll(keepingCapacity: true)
                continue
            }

            let combined: Data
            if remainder.isEmpty {
                combined = chunk
            } else {
                var merged = Data(capacity: remainder.count + chunk.count)
                merged.append(remainder)
                merged.append(chunk)
                combined = merged
                remainder.removeAll(keepingCapacity: true)
            }

            let completeFrames = combined.count / bytesPerFrame
            let alignedByteCount = completeFrames * bytesPerFrame
            if combined.count > alignedByteCount {
                remainder = combined.subdata(in: alignedByteCount..<combined.count)
            }

            guard completeFrames > 0 else {
                if chunk.isEmpty {
                    try? currentHandle?.close()
                    currentHandle = nil
                    currentIndex += 1
                    remainder.removeAll(keepingCapacity: true)
                }
                continue
            }

            let destOffset = framesFilled * bytesPerFrame
            combined.withUnsafeBytes { rawBuffer in
                guard let srcBase = rawBuffer.baseAddress else { return }
                memcpy(dstBytes.advanced(by: destOffset), srcBase, alignedByteCount)
            }
            framesFilled += completeFrames
        }

        return framesFilled
    }
}
