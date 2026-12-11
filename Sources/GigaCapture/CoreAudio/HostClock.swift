import Darwin
import Foundation

public enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public static var now: UInt64 {
        mach_absolute_time()
    }

    public static func seconds(from start: UInt64, to end: UInt64) -> Double {
        guard end > start else { return 0 }
        let nanos = Double(end - start) * Double(timebase.numer) / Double(timebase.denom)
        return nanos / 1_000_000_000.0
    }

    public static func ticks(forSeconds seconds: Double) -> UInt64 {
        guard seconds > 0 else { return 0 }
        let nanos = seconds * 1_000_000_000.0
        let rawTicks = nanos * Double(timebase.denom) / Double(timebase.numer)
        return UInt64(rawTicks.rounded())
    }
}

// Tracks active capture time across pause/resume boundaries on a shared host-time timeline.
public final class RecordingTimeline: @unchecked Sendable {
    private let lock = NSLock()
    public let startHostTime: UInt64
    private var accumulatedPausedTicks: UInt64 = 0
    private var pausedAtHostTime: UInt64?

    public init(startHostTime: UInt64 = HostClock.now) {
        self.startHostTime = startHostTime
    }

    public var isPaused: Bool {
        lock.withLock { pausedAtHostTime != nil }
    }

    public var accumulatedPausedSeconds: Double {
        lock.withLock {
            HostClock.seconds(from: 0, to: accumulatedPausedTicks)
        }
    }

    public func effectiveSeconds(at hostTime: UInt64 = HostClock.now) -> Double {
        lock.withLock {
            guard hostTime > startHostTime else { return 0 }
            let activeEnd = pausedAtHostTime.map { min($0, hostTime) } ?? hostTime
            guard activeEnd > startHostTime else { return 0 }
            let elapsedTicks = activeEnd - startHostTime
            guard elapsedTicks > accumulatedPausedTicks else { return 0 }
            return HostClock.seconds(from: 0, to: elapsedTicks - accumulatedPausedTicks)
        }
    }

    public func pause(at hostTime: UInt64 = HostClock.now) {
        lock.withLock {
            guard pausedAtHostTime == nil else { return }
            pausedAtHostTime = max(hostTime, startHostTime)
        }
    }

    public func resume(at hostTime: UInt64 = HostClock.now) {
        lock.withLock {
            guard let pausedStart = pausedAtHostTime else { return }
            if hostTime > pausedStart {
                accumulatedPausedTicks += (hostTime - pausedStart)
            }
            pausedAtHostTime = nil
        }
    }
}
