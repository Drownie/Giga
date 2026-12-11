import AVFoundation
import Foundation

public enum RecordingExportFormat: Sendable, Equatable {
    case mixedM4A
    case mixedWAV
    case separateTracks
    case originalImport
}

public enum RecordingExportError: LocalizedError {
    case missingSourceTrack(String)
    case audioFormatError

    public var errorDescription: String? {
        switch self {
        case .missingSourceTrack(let detail):
            return "Export source file missing: \(detail)"
        case .audioFormatError:
            return "Could not configure audio format for WAV export."
        }
    }
}

public final class RecordingExporter: Sendable {
    private let store: RecordingStore

    public init(store: RecordingStore) {
        self.store = store
    }

    public func export(record: RecordingRecord, format: RecordingExportFormat, to destinationURL: URL) throws {
        switch format {
        case .mixedM4A:
            let source = try primaryPlaybackURL(for: record)
            try copyReplacing(from: source, to: destinationURL)
        case .mixedWAV:
            let source = try primaryPlaybackURL(for: record)
            try transcodeToWAV(from: source, to: destinationURL)
        case .separateTracks:
            try exportSeparateTracks(for: record, into: destinationURL)
        case .originalImport:
            guard let origURL = store.fileURL(for: record.id, relativePath: record.tracks.originalRelativePath) else {
                throw RecordingExportError.missingSourceTrack("Original imported audio")
            }
            try copyReplacing(from: origURL, to: destinationURL)
        }
    }

    private func primaryPlaybackURL(for record: RecordingRecord) throws -> URL {
        if let mixed = store.fileURL(for: record.id, relativePath: record.tracks.mixedRelativePath) {
            return mixed
        }
        if let orig = store.fileURL(for: record.id, relativePath: record.tracks.originalRelativePath) {
            return orig
        }
        if let mic = store.fileURL(for: record.id, relativePath: record.tracks.microphoneRelativePath) {
            return mic
        }
        if let sys = store.fileURL(for: record.id, relativePath: record.tracks.systemRelativePath) {
            return sys
        }
        throw RecordingExportError.missingSourceTrack("No playable audio found for \(record.title)")
    }

    private func exportSeparateTracks(for record: RecordingRecord, into folderURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        var exportedCount = 0

        if let micURL = store.fileURL(for: record.id, relativePath: record.tracks.microphoneRelativePath) {
            try copyReplacing(from: micURL, to: folderURL.appendingPathComponent("microphone.m4a"))
            exportedCount += 1
        }
        if let sysURL = store.fileURL(for: record.id, relativePath: record.tracks.systemRelativePath) {
            try copyReplacing(from: sysURL, to: folderURL.appendingPathComponent("system.m4a"))
            exportedCount += 1
        }
        guard exportedCount > 0 else {
            throw RecordingExportError.missingSourceTrack("No separate microphone or system tracks exist")
        }
    }

    private func copyReplacing(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
    }

    private func transcodeToWAV(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }

        let inputFile = try AVAudioFile(forReading: sourceURL)
        let inputFormat = inputFile.processingFormat
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: inputFormat.channelCount,
            interleaved: false
        ) else {
            throw RecordingExportError.audioFormatError
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: inputFormat.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let outputFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        try streamConvert(from: inputFile, to: outputFile, outputFormat: outputFormat)
    }

    private func streamConvert(
        from inputFile: AVAudioFile,
        to outputFile: AVAudioFile,
        outputFormat: AVAudioFormat
    ) throws {
        let chunkFrames: AVAudioFrameCount = 16_384
        let inputFormat = inputFile.processingFormat
        let needsConversion = inputFormat != outputFormat
        let converter = needsConversion ? AVAudioConverter(from: inputFormat, to: outputFormat) : nil
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: chunkFrames) else {
            throw RecordingExportError.audioFormatError
        }

        while inputFile.framePosition < inputFile.length {
            readBuffer.frameLength = 0
            try inputFile.read(into: readBuffer, frameCount: chunkFrames)
            guard readBuffer.frameLength > 0 else { break }

            if let converter {
                try convertAndWrite(readBuffer, using: converter, outputFormat: outputFormat, to: outputFile)
            } else {
                try outputFile.write(from: readBuffer)
            }
        }
    }

    private func convertAndWrite(
        _ input: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        outputFormat: AVAudioFormat,
        to outputFile: AVAudioFile
    ) throws {
        let ratio = outputFormat.sampleRate / input.format.sampleRate
        let outCap = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCap) else {
            throw RecordingExportError.audioFormatError
        }

        let holder = ExportInputHolder(input)
        var convertError: NSError?
        converter.convert(to: outBuffer, error: &convertError) { _, outStatus in
            guard let next = holder.take() else {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return next
        }
        if let convertError { throw convertError }
        if outBuffer.frameLength > 0 {
            try outputFile.write(from: outBuffer)
        }
    }
}

private final class ExportInputHolder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
