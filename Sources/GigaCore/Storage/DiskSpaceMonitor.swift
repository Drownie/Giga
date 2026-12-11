import Foundation

public enum DiskSpaceCheckResult: Sendable, Equatable {
    case ok(availableBytes: Int64)
    case warning(availableBytes: Int64, message: String)
    case critical(availableBytes: Int64, message: String)
}

public final class DiskSpaceMonitor: Sendable {
    public static let minimumStartBytes: Int64 = 500 * 1_048_576
    public static let recommendedThreeHourBytes: Int64 = 4_500 * 1_048_576
    public static let liveWarningBytes: Int64 = 1_024 * 1_048_576
    public static let criticalAutoStopBytes: Int64 = 250 * 1_048_576

    private let availableBytesProvider: @Sendable (URL) throws -> Int64

    public init(availableBytesProvider: @escaping @Sendable (URL) throws -> Int64 = DiskSpaceMonitor.systemAvailableBytes) {
        self.availableBytesProvider = availableBytesProvider
    }

    public static func systemAvailableBytes(at url: URL) throws -> Int64 {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        let probeURL = existingProbeURL(from: url)
        let values = try probeURL.resourceValues(forKeys: keys)
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let basic = values.volumeAvailableCapacity {
            return Int64(basic)
        }
        return 0
    }

    private static func existingProbeURL(from url: URL) -> URL {
        var candidate = url
        while !FileManager.default.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        return candidate
    }

    public func checkBeforeStart(at directory: URL) throws -> DiskSpaceCheckResult {
        let available = try availableBytesProvider(directory)
        if available < Self.minimumStartBytes {
            let formatted = TimeFormatter.formatByteCount(available)
            let needed = TimeFormatter.formatByteCount(Self.minimumStartBytes)
            return .critical(
                availableBytes: available,
                message: "Insufficient disk space (\(formatted) free). At least \(needed) is required to start recording."
            )
        }
        if available < Self.recommendedThreeHourBytes {
            let formatted = TimeFormatter.formatByteCount(available)
            return .warning(
                availableBytes: available,
                message: "Low disk space (\(formatted) free). At least 4.5 GB is recommended for a 3-hour recording."
            )
        }
        return .ok(availableBytes: available)
    }

    public func checkDuringRecording(at directory: URL) throws -> DiskSpaceCheckResult {
        let available = try availableBytesProvider(directory)
        if available < Self.criticalAutoStopBytes {
            let formatted = TimeFormatter.formatByteCount(available)
            return .critical(
                availableBytes: available,
                message: "Critically low disk space (\(formatted) free). Stopping and saving recording safely."
            )
        }
        if available < Self.liveWarningBytes {
            let formatted = TimeFormatter.formatByteCount(available)
            return .warning(
                availableBytes: available,
                message: "Disk space is running low (\(formatted) free). Free space soon to avoid interruption."
            )
        }
        return .ok(availableBytes: available)
    }
}
