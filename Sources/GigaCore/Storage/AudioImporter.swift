import AVFoundation
import Foundation

public enum AudioImportError: LocalizedError {
    case unsupportedExtension(String)
    case unreadableFile(String)
    case noAudioTrack

    public var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            return "Unsupported audio format '.\(ext)'. Supported formats: m4a, wav, mp3, aac, caf, aiff, flac."
        case .unreadableFile(let name):
            return "Could not read audio file '\(name)'."
        case .noAudioTrack:
            return "The selected file does not contain a readable audio track."
        }
    }
}

public final class AudioImporter: Sendable {
    public static let supportedExtensions: Set<String> = [
        "m4a", "wav", "mp3", "aac", "caf", "aiff", "aif", "flac",
    ]

    private let store: RecordingStore

    public init(store: RecordingStore) {
        self.store = store
    }

    public func importAudio(from sourceURL: URL) async throws -> RecordingRecord {
        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw AudioImportError.unsupportedExtension(ext)
        }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        guard FileManager.default.isReadableFile(atPath: sourceURL.path) else {
            throw AudioImportError.unreadableFile(sourceURL.lastPathComponent)
        }

        let metadata = try await inspectAudio(at: sourceURL)
        let id = UUID()
        let bundleDir = store.directory(for: id)
        let originalDir = bundleDir.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: originalDir, withIntermediateDirectories: true)

        let filename = sourceURL.lastPathComponent
        let destURL = originalDir.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let now = Date()
        let title = sourceURL.deletingPathExtension().lastPathComponent
        let relativePath = "original/\(filename)"
        let sizeBytes = store.computeBundleSize(for: id)

        let record = RecordingRecord(
            id: id,
            title: title.isEmpty ? "Imported Audio" : title,
            createdAt: now,
            updatedAt: now,
            durationSeconds: metadata.durationSeconds,
            origin: .imported,
            status: .ready,
            wasRecovered: false,
            totalSizeBytes: sizeBytes,
            tracks: RecordingTracks(
                originalRelativePath: relativePath,
                sampleRate: metadata.sampleRate,
                formatDescription: "\(ext.uppercased()) (Imported Original)"
            )
        )
        try store.save(record)
        return record
    }

    private func inspectAudio(at url: URL) async throws -> (durationSeconds: Double, sampleRate: Int) {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let firstTrack = audioTracks.first else {
            throw AudioImportError.noAudioTrack
        }
        let cmDuration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(cmDuration)
        guard seconds.isFinite, seconds > 0 else {
            throw AudioImportError.noAudioTrack
        }
        let descriptions = try await firstTrack.load(.formatDescriptions)
        var detectedRate = 48_000
        if let desc = descriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
           asbd.mSampleRate > 0 {
            detectedRate = Int(asbd.mSampleRate.rounded())
        }
        return (seconds, detectedRate)
    }
}
