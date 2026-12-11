import Foundation

public enum CaptureTrackKind: String, Codable, Sendable, CaseIterable {
    case microphone
    case systemAudio
    // Reserved for future screen recording integration without changing capture session boundaries.
    case screenVideo
}

public enum CaptureState: String, Codable, Sendable, Equatable {
    case idle
    case recording
    case paused
    case finalizing
}

public struct CaptureSessionConfiguration: Sendable, Equatable {
    public var captureMicrophone: Bool
    public var captureSystemAudio: Bool
    public var microphoneDeviceUID: String?
    public var sampleRate: Double
    public var segmentDurationSeconds: Int

    public init(
        captureMicrophone: Bool = true,
        captureSystemAudio: Bool = true,
        microphoneDeviceUID: String? = nil,
        sampleRate: Double = 48_000,
        segmentDurationSeconds: Int = 60
    ) {
        self.captureMicrophone = captureMicrophone
        self.captureSystemAudio = captureSystemAudio
        self.microphoneDeviceUID = microphoneDeviceUID
        self.sampleRate = sampleRate
        self.segmentDurationSeconds = segmentDurationSeconds
    }
}

public struct CaptureHealthEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case droppedBuffers(count: Int, frames: Int64, reason: String)
        case sourceInterrupted(reason: String)
        case sourceRecovered
        case writeError(message: String)
        case silenceHint(message: String)
        case lowDiskSpace(availableBytes: Int64, critical: Bool)
    }

    public let timestamp: Date
    public let track: CaptureTrackKind
    public let kind: Kind

    public init(timestamp: Date = Date(), track: CaptureTrackKind, kind: Kind) {
        self.timestamp = timestamp
        self.track = track
        self.kind = kind
    }

    public var isCriticalWarning: Bool {
        switch kind {
        case .lowDiskSpace(_, let critical):
            return critical
        case .sourceInterrupted, .writeError, .droppedBuffers:
            return true
        case .sourceRecovered, .silenceHint:
            return false
        }
    }
}

public protocol CaptureSessionProtocol: AnyObject, Sendable {
    var state: CaptureState { get }
    var elapsedSeconds: TimeInterval { get }
    var onLevels: (@Sendable (_ microphone: Float, _ system: Float) -> Void)? { get set }
    var onHealthEvent: (@Sendable (CaptureHealthEvent) -> Void)? { get set }

    func start(configuration: CaptureSessionConfiguration, title: String) async throws -> UUID
    func pause() async throws
    func resume() async throws
    func stop() async throws -> UUID?
}
