import CryptoKit
import Foundation

public enum ModelManagerError: LocalizedError {
    case unknownModel(String)
    case httpError(Int)
    case checksumMismatch(expected: String, actual: String)
    case downloadCancelled

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let id):
            return "Unknown Whisper model '\(id)'."
        case .httpError(let status):
            return "Model download failed with HTTP status \(status)."
        case .checksumMismatch(let expected, let actual):
            return "Downloaded model checksum mismatch (expected \(expected.prefix(12))..., got \(actual.prefix(12))...)."
        case .downloadCancelled:
            return "Model download cancelled."
        }
    }
}

public final class ModelManager: @unchecked Sendable {
    public let modelsDirectory: URL
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var activeTasks: [String: URLSessionDownloadTask] = [:]

    public static var defaultModelsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Giga", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public init(modelsDirectory: URL = ModelManager.defaultModelsDirectory) {
        self.modelsDirectory = modelsDirectory
    }

    public func ensureModelsDirectory() throws {
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    public func localURL(for spec: WhisperModelSpec) -> URL {
        modelsDirectory.appendingPathComponent(spec.filename)
    }

    public func isInstalled(_ spec: WhisperModelSpec) -> Bool {
        let url = localURL(for: spec)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        let attrs = try? fileManager.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return size == spec.expectedBytes
    }

    public func verifyIntegrity(of spec: WhisperModelSpec) throws -> Bool {
        let url = localURL(for: spec)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        let digest = try Self.sha256HexStreaming(of: url)
        return digest.lowercased() == spec.sha256.lowercased()
    }

    public func deleteModel(_ spec: WhisperModelSpec) throws {
        let url = localURL(for: spec)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    public func cancelDownload(modelID: String) {
        let task = lock.withLock { () -> URLSessionDownloadTask? in
            activeTasks[modelID]
        }
        task?.cancel()
    }

    public func download(
        _ spec: WhisperModelSpec,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        if isInstalled(spec) {
            onProgress(1.0)
            return localURL(for: spec)
        }

        try ensureModelsDirectory()
        let destURL = localURL(for: spec)
        let partURL = modelsDirectory.appendingPathComponent("\(spec.filename).part-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: partURL) }

        let tempLocation = try await performDownload(spec: spec, onProgress: onProgress)
        try? fileManager.removeItem(at: partURL)
        try fileManager.moveItem(at: tempLocation, to: partURL)

        let actualSHA = try Self.sha256HexStreaming(of: partURL)
        guard actualSHA.lowercased() == spec.sha256.lowercased() else {
            throw ModelManagerError.checksumMismatch(expected: spec.sha256, actual: actualSHA)
        }

        if fileManager.fileExists(atPath: destURL.path) {
            _ = try fileManager.replaceItemAt(destURL, withItemAt: partURL)
        } else {
            try fileManager.moveItem(at: partURL, to: destURL)
        }

        onProgress(1.0)
        return destURL
    }

    private func performDownload(
        spec: WhisperModelSpec,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadSessionDelegate(
                expectedBytes: spec.expectedBytes,
                onProgress: onProgress,
                onComplete: { [weak self] result in
                    _ = self?.lock.withLock { self?.activeTasks.removeValue(forKey: spec.id) }
                    continuation.resume(with: result)
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 3600
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: spec.downloadURL)
            delegate.attachSession(session)

            lock.withLock {
                activeTasks[spec.id] = task
            }
            task.resume()
        }
    }

    public static func sha256HexStreaming(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int64
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var onComplete: (@Sendable (Result<URL, Error>) -> Void)?
    private var session: URLSession?
    private var copiedTempURL: URL?

    init(
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.expectedBytes = expectedBytes
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    func attachSession(_ session: URLSession) {
        lock.withLock { self.session = session }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let denom = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        guard denom > 0 else { return }
        let fraction = max(0.0, min(0.99, Double(totalBytesWritten) / Double(denom)))
        onProgress(fraction)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            finish(with: .failure(ModelManagerError.httpError(http.statusCode)))
            return
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("giga-dl-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
            lock.withLock { copiedTempURL = tempCopy }
            finish(with: .success(tempCopy))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(with: .failure(ModelManagerError.downloadCancelled))
        } else {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        let (completion, attachedSession) = lock.withLock { () -> ((@Sendable (Result<URL, Error>) -> Void)?, URLSession?) in
            defer {
                onComplete = nil
                session = nil
            }
            return (onComplete, session)
        }
        attachedSession?.finishTasksAndInvalidate()
        completion?(result)
    }
}
