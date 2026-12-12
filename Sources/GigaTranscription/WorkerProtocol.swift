import Foundation

public struct WorkerEventLine: Codable, Sendable, Equatable {
    public let type: String
    public let percent: Int?
    public let id: Int?
    public let startMs: Int?
    public let endMs: Int?
    public let language: String?
    public let text: String?
    public let avgLogProb: Float?
    public let detectedLanguages: [String]?
    public let durationMs: Int?
    public let elapsedMs: Int?
    public let metal: Bool?
    public let strategy: String?
    public let message: String?
}

public enum WorkerLocatorError: LocalizedError {
    case workerNotFound([String])

    public var errorDescription: String? {
        switch self {
        case .workerNotFound(let searched):
            return "GigaWhisperWorker binary not found. Searched: \(searched.joined(separator: ", "))."
        }
    }
}

public enum WorkerLocator {
    public static func resolveWorkerURL(bundle: Bundle = .main) throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let envPath = ProcessInfo.processInfo.environment["GIGA_WHISPER_WORKER"], !envPath.isEmpty {
            candidates.append(URL(fileURLWithPath: envPath))
        }

        let helpersDir = bundle.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
        candidates.append(helpersDir.appendingPathComponent("GigaWhisperWorker"))

        if let execDir = bundle.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("GigaWhisperWorker"))
            candidates.append(
                execDir.deletingLastPathComponent()
                    .appendingPathComponent("Helpers", isDirectory: true)
                    .appendingPathComponent("GigaWhisperWorker")
            )
        }

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("build/helpers/GigaWhisperWorker"))

        // Walk up from #filePath so swift test runs locate <repo>/build/helpers/GigaWhisperWorker reliably.
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // GigaTranscription
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Repo root
        candidates.append(packageRoot.appendingPathComponent("build/helpers/GigaWhisperWorker"))

        for url in candidates where fm.isExecutableFile(atPath: url.path) {
            return url
        }

        throw WorkerLocatorError.workerNotFound(candidates.map(\.path))
    }
}
