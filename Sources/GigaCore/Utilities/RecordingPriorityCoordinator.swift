import Foundation

public extension Notification.Name {
    static let gigaCaptureActivityDidChange = Notification.Name("com.giga.app.captureActivityDidChange")
}

// Coordinates system resource priority so background tasks (Milestone 2 transcription)
// defer or pause automatically whenever recording capture is active.
public final class RecordingPriorityCoordinator: @unchecked Sendable {
    public static let shared = RecordingPriorityCoordinator()

    private let lock = NSLock()
    private var captureActive = false

    public init() {}

    public var isCaptureActive: Bool {
        lock.withLock { captureActive }
    }

    public func setCaptureActive(_ active: Bool) {
        let changed = lock.withLock { () -> Bool in
            guard captureActive != active else { return false }
            captureActive = active
            return true
        }
        guard changed else { return }
        NotificationCenter.default.post(
            name: .gigaCaptureActivityDidChange,
            object: self,
            userInfo: ["isCaptureActive": active]
        )
    }
}
