import AVFoundation
import CoreMedia
import Foundation

import GigaCore

public enum AudioPreprocessorError: LocalizedError {
    case missingPlayableAudio(String)
    case audioFormatError
    case readerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingPlayableAudio(let title):
            return "No playable audio track found for '\(title)'."
        case .audioFormatError:
            return "Could not configure 16 kHz mono PCM format for Whisper."
        case .readerFailed(let reason):
            return "Audio decoding failed: \(reason)"
        }
    }
}

// Non-destructively decodes and downmixes recordings or imported files to a temporary 16 kHz mono WAV.
public final class AudioPreprocessor: Sendable {
    private let store: RecordingStore

    public init(store: RecordingStore) {
        self.store = store
    }

    public func resolveSourceAudioURL(for record: RecordingRecord) throws -> URL {
        let candidates: [String?] = [
            record.tracks.mixedRelativePath,
            record.tracks.originalRelativePath,
            record.tracks.microphoneRelativePath,
            record.tracks.systemRelativePath,
        ]
        for rel in candidates {
            if let url = store.fileURL(for: record.id, relativePath: rel) {
                return url
            }
        }
        throw AudioPreprocessorError.missingPlayableAudio(record.title)
    }

    public func prepareWhisperWAV(for record: RecordingRecord) async throws -> URL {
        let sourceURL = try resolveSourceAudioURL(for: record)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("giga-whisper-\(record.id.uuidString)-\(UUID().uuidString).wav")

        try await convertTo16kMonoWAV(from: sourceURL, to: tempURL)
        return tempURL
    }

    public func convertTo16kMonoWAV(from sourceURL: URL, to destinationURL: URL) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        do {
            try convertWithAVAudioFile(from: sourceURL, to: destinationURL)
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            try await convertWithAVAssetReader(from: sourceURL, to: destinationURL)
        }
    }

    private func convertWithAVAudioFile(from sourceURL: URL, to destinationURL: URL) throws {
        let inputFile = try AVAudioFile(forReading: sourceURL)
        let srcFormat = inputFile.processingFormat
        guard let monoProcessingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioPreprocessorError.audioFormatError
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let outFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        guard let srcMonoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: srcFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioPreprocessorError.audioFormatError
        }

        let needsResample = abs(srcFormat.sampleRate - 16_000) > 0.5
        let converter = needsResample ? AVAudioConverter(from: srcMonoFormat, to: monoProcessingFormat) : nil
        let chunkFrames: AVAudioFrameCount = 65_536

        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames),
              let monoInputBuffer = AVAudioPCMBuffer(pcmFormat: srcMonoFormat, frameCapacity: chunkFrames) else {
            throw AudioPreprocessorError.audioFormatError
        }

        while inputFile.framePosition < inputFile.length {
            readBuffer.frameLength = 0
            try inputFile.read(into: readBuffer, frameCount: chunkFrames)
            guard readBuffer.frameLength > 0 else { break }

            downmixToMono(source: readBuffer, destination: monoInputBuffer)

            if let converter {
                try convertAndWrite(
                    input: monoInputBuffer,
                    converter: converter,
                    outputFormat: monoProcessingFormat,
                    to: outFile
                )
            } else {
                try outFile.write(from: monoInputBuffer)
            }
        }
    }

    private func convertWithAVAssetReader(from sourceURL: URL, to destinationURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw AudioPreprocessorError.readerFailed("No audio tracks in asset.")
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let trackOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            throw AudioPreprocessorError.readerFailed("Cannot configure AVAssetReader output.")
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            throw AudioPreprocessorError.readerFailed(reader.error?.localizedDescription ?? "Failed to start AVAssetReader.")
        }

        guard let int16MonoFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw AudioPreprocessorError.audioFormatError
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let outFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: wavSettings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var totalLength = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let dataPointer, totalLength >= 2 else { continue }
            let frameCount = AVAudioFrameCount(totalLength / MemoryLayout<Int16>.size)
            guard let pcmBuf = AVAudioPCMBuffer(pcmFormat: int16MonoFormat, frameCapacity: frameCount),
                  let dst = pcmBuf.int16ChannelData?[0] else {
                continue
            }
            pcmBuf.frameLength = frameCount
            memcpy(dst, dataPointer, Int(frameCount) * MemoryLayout<Int16>.size)
            try outFile.write(from: pcmBuf)
        }

        if reader.status == .failed {
            throw AudioPreprocessorError.readerFailed(reader.error?.localizedDescription ?? "AVAssetReader failed.")
        }
    }

    private func downmixToMono(source: AVAudioPCMBuffer, destination: AVAudioPCMBuffer) {
        let frames = Int(source.frameLength)
        destination.frameLength = source.frameLength
        guard frames > 0,
              let srcData = source.floatChannelData,
              let dstData = destination.floatChannelData?[0] else {
            return
        }
        let channels = Int(source.format.channelCount)
        if channels == 1 {
            memcpy(dstData, srcData[0], frames * MemoryLayout<Float>.size)
            return
        }
        if channels == 2 {
            let left = srcData[0]
            let right = srcData[1]
            for i in 0..<frames {
                dstData[i] = 0.5 * (left[i] + right[i])
            }
            return
        }
        let scale = 1.0 / Float(channels)
        for i in 0..<frames {
            var sum: Float = 0
            for ch in 0..<channels {
                sum += srcData[ch][i]
            }
            dstData[i] = sum * scale
        }
    }

    private func convertAndWrite(
        input: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat,
        to outFile: AVAudioFile
    ) throws {
        let ratio = outputFormat.sampleRate / input.format.sampleRate
        let cap = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: cap) else {
            throw AudioPreprocessorError.audioFormatError
        }

        let holder = PreprocessInputHolder(input)
        var convertError: NSError?
        converter.convert(to: output, error: &convertError) { _, status in
            guard let buf = holder.take() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return buf
        }
        if let convertError { throw convertError }
        if output.frameLength > 0 {
            try outFile.write(from: output)
        }
    }
}

private final class PreprocessInputHolder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
