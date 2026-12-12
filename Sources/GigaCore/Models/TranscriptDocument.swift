import Foundation

public enum TranscriptionLanguageMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto
    case indonesian = "id"
    case english = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto / Mixed (ID + EN)"
        case .indonesian: return "Indonesian (id)"
        case .english: return "English (en)"
        }
    }

    public var workerArgument: String {
        rawValue
    }
}

public enum TranscriptionStrategy: String, Codable, Sendable, CaseIterable, Identifiable {
    case standard
    case standardVAD = "standard_vad"
    case vadPerChunk = "vad_per_chunk"

    public static let defaultStrategy: TranscriptionStrategy = .vadPerChunk

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vadPerChunk: return "VAD Per-Chunk Mixed (Recommended)"
        case .standardVAD: return "Standard + Silero VAD"
        case .standard: return "Standard (Single Pass)"
        }
    }

    public var workerArgument: String {
        rawValue
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let startMs: Int
    public let endMs: Int
    public let language: String
    public let text: String
    public let avgLogProb: Float?

    public init(
        id: Int,
        startMs: Int,
        endMs: Int,
        language: String,
        text: String,
        avgLogProb: Float? = nil
    ) {
        self.id = id
        self.startMs = max(0, startMs)
        self.endMs = max(max(0, startMs), endMs)
        self.language = language
        self.text = text
        self.avgLogProb = avgLogProb
    }
}

// Structured, versioned transcript schema stored independently of AI agents for future consumers.
public struct TranscriptDocument: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let recordingId: UUID
    public let createdAt: Date
    public let engine: String
    public let modelId: String
    public let languageMode: TranscriptionLanguageMode
    public let strategy: TranscriptionStrategy
    public let detectedLanguages: [String]
    public let durationMs: Int
    public let processingElapsedMs: Int
    public let segments: [TranscriptSegment]

    public init(
        schemaVersion: Int = 1,
        recordingId: UUID,
        createdAt: Date = Date(),
        engine: String = "whisper.cpp",
        modelId: String,
        languageMode: TranscriptionLanguageMode,
        strategy: TranscriptionStrategy,
        detectedLanguages: [String],
        durationMs: Int,
        processingElapsedMs: Int,
        segments: [TranscriptSegment]
    ) {
        self.schemaVersion = schemaVersion
        self.recordingId = recordingId
        self.createdAt = createdAt
        self.engine = engine
        self.modelId = modelId
        self.languageMode = languageMode
        self.strategy = strategy
        self.detectedLanguages = detectedLanguages
        self.durationMs = max(0, durationMs)
        self.processingElapsedMs = max(0, processingElapsedMs)
        self.segments = segments
    }
}
