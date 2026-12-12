import Foundation

public enum RecordingStoreError: LocalizedError {
    case emptyTitle
    case recordingNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyTitle:
            return "Recording title cannot be empty."
        case .recordingNotFound(let id):
            return "Recording \(id.uuidString) could not be found."
        }
    }
}

public final class RecordingStore: @unchecked Sendable {
    public let rootDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public static var defaultRootDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Giga", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    public init(rootDirectory: URL = RecordingStore.defaultRootDirectory) {
        self.rootDirectory = rootDirectory

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func ensureRootDirectory() throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    public func directory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func manifestURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("recording.json")
    }

    public func sessionManifestURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("session.json")
    }

    public func transcriptURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("transcript.json")
    }

    public func loadAll() throws -> [RecordingRecord] {
        try ensureRootDirectory()
        let contents = try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var records: [RecordingRecord] = []
        for url in contents {
            let recordURL = url.appendingPathComponent("recording.json")
            guard fileManager.fileExists(atPath: recordURL.path),
                  let data = try? Data(contentsOf: recordURL),
                  let record = try? decoder.decode(RecordingRecord.self, from: data) else {
                continue
            }
            records.append(record)
        }
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    public func load(id: UUID) throws -> RecordingRecord {
        let url = manifestURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else {
            throw RecordingStoreError.recordingNotFound(id)
        }
        let data = try Data(contentsOf: url)
        return try decoder.decode(RecordingRecord.self, from: data)
    }

    public func save(_ record: RecordingRecord) throws {
        let dir = directory(for: record.id)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(record)
        try writeAtomically(data: data, to: manifestURL(for: record.id))
    }

    public func saveSessionManifest(_ manifest: SessionManifest) throws {
        let dir = directory(for: manifest.recordingId)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(manifest)
        try writeAtomically(data: data, to: sessionManifestURL(for: manifest.recordingId))
    }

    public func loadSessionManifest(in bundleDirectory: URL) -> SessionManifest? {
        let url = bundleDirectory.appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(SessionManifest.self, from: data)
    }

    @discardableResult
    public func saveTranscript(_ transcript: TranscriptDocument) throws -> RecordingRecord {
        let dir = directory(for: transcript.recordingId)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(transcript)
        try writeAtomically(data: data, to: transcriptURL(for: transcript.recordingId))

        var record = try load(id: transcript.recordingId)
        record.transcriptPath = "transcript.json"
        record.updatedAt = Date()
        record.totalSizeBytes = computeBundleSize(for: transcript.recordingId)
        try save(record)
        return record
    }

    public func loadTranscript(for id: UUID) throws -> TranscriptDocument? {
        let url = transcriptURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try decoder.decode(TranscriptDocument.self, from: data)
    }

    @discardableResult
    public func rename(id: UUID, newTitle: String) throws -> RecordingRecord {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RecordingStoreError.emptyTitle }
        var record = try load(id: id)
        record.title = trimmed
        record.updatedAt = Date()
        try save(record)
        return record
    }

    public func delete(id: UUID) throws {
        let dir = directory(for: id)
        guard fileManager.fileExists(atPath: dir.path) else {
            throw RecordingStoreError.recordingNotFound(id)
        }
        do {
            try fileManager.trashItem(at: dir, resultingItemURL: nil)
        } catch {
            try fileManager.removeItem(at: dir)
        }
    }

    public func fileURL(for id: UUID, relativePath: String?) -> URL? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        let url = directory(for: id).appendingPathComponent(relativePath)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public func computeBundleSize(for id: UUID) -> Int64 {
        let dir = directory(for: id)
        guard let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    private func writeAtomically(data: Data, to destination: URL) throws {
        let tempURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: destination)
        }
    }
}
