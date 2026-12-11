import Foundation

import GigaCore

public struct RecoveryReport: Sendable, Equatable {
    public let recoveredRecordIds: [UUID]
    public let failedRecordIds: [UUID]

    public init(recoveredRecordIds: [UUID], failedRecordIds: [UUID]) {
        self.recoveredRecordIds = recoveredRecordIds
        self.failedRecordIds = failedRecordIds
    }
}

public final class CrashRecoveryService: Sendable {
    private let store: RecordingStore
    private let finalizer: TrackFinalizer

    public init(store: RecordingStore, finalizer: TrackFinalizer? = nil) {
        self.store = store
        self.finalizer = finalizer ?? TrackFinalizer(store: store)
    }

    public func recoverPendingRecordings(excluding activeRecordingID: UUID? = nil) throws -> RecoveryReport {
        try store.ensureRootDirectory()
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: store.rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        var recovered: [UUID] = []
        var failed: [UUID] = []

        for bundleDir in entries {
            guard let id = UUID(uuidString: bundleDir.lastPathComponent),
                  id != activeRecordingID else {
                continue
            }
            let session = store.loadSessionManifest(in: bundleDir)
            let existing = try? store.load(id: id)

            let needsRecovery = session != nil
                || existing?.status == .recording
                || existing?.status == .paused
                || existing?.status == .finalizing

            guard needsRecovery else { continue }

            let manifest = session ?? SessionManifest(
                recordingId: id,
                title: existing?.title ?? TimeFormatter.defaultRecordingTitle(),
                startedAt: existing?.createdAt ?? Date(),
                state: .finalizing,
                micRecorded: existing?.tracks.microphoneRelativePath != nil,
                systemRecorded: existing?.tracks.systemRelativePath != nil,
                diagnostics: existing?.diagnostics ?? CaptureDiagnostics()
            )

            let stagingDir = bundleDir.appendingPathComponent("staging", isDirectory: true)
            if !hasNonEmptySegments(in: stagingDir) {
                try? fm.removeItem(at: bundleDir)
                continue
            }

            do {
                let record = try finalizer.finalize(
                    bundleDirectory: bundleDir,
                    manifest: manifest,
                    diagnostics: manifest.diagnostics,
                    wasRecovered: true
                )
                recovered.append(record.id)
            } catch {
                failed.append(id)
            }
        }

        return RecoveryReport(recoveredRecordIds: recovered, failedRecordIds: failed)
    }

    public func retryFinalization(for id: UUID) throws -> RecordingRecord {
        let bundleDir = store.directory(for: id)
        let existing = try? store.load(id: id)
        let session = store.loadSessionManifest(in: bundleDir)

        let manifest = session ?? SessionManifest(
            recordingId: id,
            title: existing?.title ?? TimeFormatter.defaultRecordingTitle(),
            startedAt: existing?.createdAt ?? Date(),
            state: .finalizing,
            micRecorded: true,
            systemRecorded: true,
            diagnostics: existing?.diagnostics ?? CaptureDiagnostics()
        )

        return try finalizer.finalize(
            bundleDirectory: bundleDir,
            manifest: manifest,
            diagnostics: existing?.diagnostics ?? manifest.diagnostics,
            wasRecovered: existing?.wasRecovered ?? false
        )
    }

    private func hasNonEmptySegments(in stagingDir: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: stagingDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "pcm" else { continue }
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0 { return true }
        }
        return false
    }
}
