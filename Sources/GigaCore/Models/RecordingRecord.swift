import Foundation

public enum RecordingOrigin: String, Codable, Sendable, Equatable {
    case recorded
    case imported
}

public enum RecordingStatus: String, Codable, Sendable, Equatable {
    case recording
    case paused
    case finalizing
    case ready
    case finalizationFailed
}

public struct RecordingWarning: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let source: String
    public let code: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        source: String,
        code: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.code = code
        self.message = message
    }
}

public struct CaptureDiagnostics: Codable, Sendable, Equatable {
    public var droppedBuffersMic: Int
    public var droppedBuffersSystem: Int
    public var droppedFramesMic: Int64
    public var droppedFramesSystem: Int64
    public var writeErrorsMic: Int
    public var writeErrorsSystem: Int
    public var deviceRebuildsMic: Int
    public var deviceRebuildsSystem: Int
    public var warnings: [RecordingWarning]

    public init(
        droppedBuffersMic: Int = 0,
        droppedBuffersSystem: Int = 0,
        droppedFramesMic: Int64 = 0,
        droppedFramesSystem: Int64 = 0,
        writeErrorsMic: Int = 0,
        writeErrorsSystem: Int = 0,
        deviceRebuildsMic: Int = 0,
        deviceRebuildsSystem: Int = 0,
        warnings: [RecordingWarning] = []
    ) {
        self.droppedBuffersMic = droppedBuffersMic
        self.droppedBuffersSystem = droppedBuffersSystem
        self.droppedFramesMic = droppedFramesMic
        self.droppedFramesSystem = droppedFramesSystem
        self.writeErrorsMic = writeErrorsMic
        self.writeErrorsSystem = writeErrorsSystem
        self.deviceRebuildsMic = deviceRebuildsMic
        self.deviceRebuildsSystem = deviceRebuildsSystem
        self.warnings = warnings
    }

    public var totalDroppedBuffers: Int {
        droppedBuffersMic + droppedBuffersSystem
    }

    public var totalWriteErrors: Int {
        writeErrorsMic + writeErrorsSystem
    }

    public var hasIssues: Bool {
        totalDroppedBuffers > 0 || totalWriteErrors > 0 || !warnings.isEmpty
    }
}

public struct RecordingTracks: Codable, Sendable, Equatable {
    public var microphoneRelativePath: String?
    public var systemRelativePath: String?
    public var mixedRelativePath: String?
    public var originalRelativePath: String?
    public var sampleRate: Int
    public var formatDescription: String

    public init(
        microphoneRelativePath: String? = nil,
        systemRelativePath: String? = nil,
        mixedRelativePath: String? = nil,
        originalRelativePath: String? = nil,
        sampleRate: Int = 48_000,
        formatDescription: String = "48 kHz AAC (.m4a)"
    ) {
        self.microphoneRelativePath = microphoneRelativePath
        self.systemRelativePath = systemRelativePath
        self.mixedRelativePath = mixedRelativePath
        self.originalRelativePath = originalRelativePath
        self.sampleRate = sampleRate
        self.formatDescription = formatDescription
    }
}

public struct RecordingRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var durationSeconds: Double
    public let origin: RecordingOrigin
    public var status: RecordingStatus
    public var wasRecovered: Bool
    public var totalSizeBytes: Int64
    public var tracks: RecordingTracks
    public var diagnostics: CaptureDiagnostics
    public var lastError: String?
    // Reserved for Milestone 2 transcript storage; unused in Milestone 1.
    public var transcriptPath: String?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        durationSeconds: Double = 0,
        origin: RecordingOrigin,
        status: RecordingStatus,
        wasRecovered: Bool = false,
        totalSizeBytes: Int64 = 0,
        tracks: RecordingTracks = RecordingTracks(),
        diagnostics: CaptureDiagnostics = CaptureDiagnostics(),
        lastError: String? = nil,
        transcriptPath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.durationSeconds = durationSeconds
        self.origin = origin
        self.status = status
        self.wasRecovered = wasRecovered
        self.totalSizeBytes = totalSizeBytes
        self.tracks = tracks
        self.diagnostics = diagnostics
        self.lastError = lastError
        self.transcriptPath = transcriptPath
    }
}
