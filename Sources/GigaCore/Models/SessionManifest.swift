import Foundation

public struct SessionManifest: Codable, Sendable, Equatable {
    public let recordingId: UUID
    public var title: String
    public let startedAt: Date
    public var state: RecordingStatus
    public let sampleRate: Int
    public let micChannels: Int
    public let systemChannels: Int
    public let bitsPerSample: Int
    public let segmentDurationSeconds: Int
    public var micRecorded: Bool
    public var systemRecorded: Bool
    public var accumulatedPausedSeconds: Double
    public var lastUpdatedAt: Date
    public var diagnostics: CaptureDiagnostics

    public init(
        recordingId: UUID,
        title: String,
        startedAt: Date = Date(),
        state: RecordingStatus = .recording,
        sampleRate: Int = 48_000,
        micChannels: Int = 1,
        systemChannels: Int = 2,
        bitsPerSample: Int = 16,
        segmentDurationSeconds: Int = 60,
        micRecorded: Bool,
        systemRecorded: Bool,
        accumulatedPausedSeconds: Double = 0,
        lastUpdatedAt: Date = Date(),
        diagnostics: CaptureDiagnostics = CaptureDiagnostics()
    ) {
        self.recordingId = recordingId
        self.title = title
        self.startedAt = startedAt
        self.state = state
        self.sampleRate = sampleRate
        self.micChannels = micChannels
        self.systemChannels = systemChannels
        self.bitsPerSample = bitsPerSample
        self.segmentDurationSeconds = segmentDurationSeconds
        self.micRecorded = micRecorded
        self.systemRecorded = systemRecorded
        self.accumulatedPausedSeconds = accumulatedPausedSeconds
        self.lastUpdatedAt = lastUpdatedAt
        self.diagnostics = diagnostics
    }
}
