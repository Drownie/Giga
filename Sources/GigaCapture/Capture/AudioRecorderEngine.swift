import Foundation

import GigaCore

public enum RecorderEngineError: LocalizedError {
    case alreadyRecording
    case notRecording
    case notPaused
    case noSourcesEnabled
    case insufficientDiskSpace(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording session is already active."
        case .notRecording:
            return "No active recording session."
        case .notPaused:
            return "Recording is not currently paused."
        case .noSourcesEnabled:
            return "Enable at least one audio source (Microphone or System Audio) in Settings."
        case .insufficientDiskSpace(let message):
            return message
        }
    }
}

public final class AudioRecorderEngine: CaptureSessionProtocol, @unchecked Sendable {
    public var onLevels: (@Sendable (_ microphone: Float, _ system: Float) -> Void)?
    public var onHealthEvent: (@Sendable (CaptureHealthEvent) -> Void)?
    public var onRecordCommitted: (@Sendable (RecordingRecord) -> Void)?
    public var onStateChanged: (@Sendable (CaptureState) -> Void)?

    private let store: RecordingStore
    private let diskMonitor: DiskSpaceMonitor
    private let finalizer: TrackFinalizer
    private let lock = NSLock()

    private var currentState: CaptureState = .idle
    private var timeline: RecordingTimeline?
    private var activeManifest: SessionManifest?
    private var activeBundleDir: URL?
    private var diagnostics = CaptureDiagnostics()
    private var micWriter: CrashSafeSegmentWriter?
    private var sysWriter: CrashSafeSegmentWriter?
    private var micCapture: MicrophoneCapture?
    private var sysCapture: ProcessTapCapture?
    private var currentLevels: (mic: Float, sys: Float) = (0, 0)
    private var activityToken: NSObjectProtocol?
    private var watchdogTimer: DispatchSourceTimer?
    private var diskCheckTicks = 0
    private var lastMicStallAlertHostTime: UInt64 = 0
    private var emittedSilenceHint = false
    private var startedAtHostTime: UInt64 = 0

    public init(
        store: RecordingStore,
        diskMonitor: DiskSpaceMonitor = DiskSpaceMonitor(),
        finalizer: TrackFinalizer? = nil
    ) {
        self.store = store
        self.diskMonitor = diskMonitor
        self.finalizer = finalizer ?? TrackFinalizer(store: store)
    }

    public var state: CaptureState {
        lock.withLock { currentState }
    }

    public var elapsedSeconds: TimeInterval {
        lock.withLock { timeline?.effectiveSeconds() ?? 0 }
    }

    public var activeRecordingID: UUID? {
        lock.withLock { activeManifest?.recordingId }
    }

    @discardableResult
    public func start(configuration: CaptureSessionConfiguration, title: String) async throws -> UUID {
        guard state == .idle else { throw RecorderEngineError.alreadyRecording }
        guard configuration.captureMicrophone || configuration.captureSystemAudio else {
            throw RecorderEngineError.noSourcesEnabled
        }

        try store.ensureRootDirectory()
        switch try diskMonitor.checkBeforeStart(at: store.rootDirectory) {
        case .critical(_, let message):
            throw RecorderEngineError.insufficientDiskSpace(message)
        case .warning(let available, _):
            emitHealthEvent(
                CaptureHealthEvent(track: .systemAudio, kind: .lowDiskSpace(availableBytes: available, critical: false))
            )
        case .ok:
            break
        }

        if configuration.captureMicrophone {
            if AudioPermissions.microphoneStatus == .notDetermined {
                _ = await AudioPermissions.requestMicrophone()
            }
            guard AudioPermissions.microphoneStatus != .denied else {
                throw MicrophoneCaptureError.permissionDenied
            }
        }

        let id = UUID()
        let bundleDir = store.directory(for: id)
        let stagingDir = bundleDir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let nowHostTime = HostClock.now
        let sessionTimeline = RecordingTimeline(startHostTime: nowHostTime)
        let manifest = SessionManifest(
            recordingId: id,
            title: title,
            startedAt: Date(),
            state: .recording,
            sampleRate: Int(configuration.sampleRate),
            micChannels: 1,
            systemChannels: 2,
            bitsPerSample: 16,
            segmentDurationSeconds: configuration.segmentDurationSeconds,
            micRecorded: configuration.captureMicrophone,
            systemRecorded: configuration.captureSystemAudio
        )

        var newMicWriter: CrashSafeSegmentWriter?
        var newSysWriter: CrashSafeSegmentWriter?
        var newMicCapture: MicrophoneCapture?
        var newSysCapture: ProcessTapCapture?

        do {
            try store.saveSessionManifest(manifest)

            if configuration.captureSystemAudio {
                let writer = try CrashSafeSegmentWriter(
                    track: .systemAudio,
                    directory: stagingDir.appendingPathComponent("system", isDirectory: true),
                    sampleRate: configuration.sampleRate,
                    channels: 2,
                    segmentDurationSeconds: configuration.segmentDurationSeconds,
                    timeline: sessionTimeline
                )
                writer.onLevel = { [weak self] level in self?.updateLevel(system: level) }
                writer.onHealthEvent = { [weak self] event in self?.recordHealthEvent(event) }
                newSysWriter = writer

                let capture = ProcessTapCapture()
                capture.onHealthEvent = { [weak self] event in self?.recordHealthEvent(event) }
                try capture.start(writer: writer)
                newSysCapture = capture
            }

            if configuration.captureMicrophone {
                let writer = try CrashSafeSegmentWriter(
                    track: .microphone,
                    directory: stagingDir.appendingPathComponent("mic", isDirectory: true),
                    sampleRate: configuration.sampleRate,
                    channels: 1,
                    segmentDurationSeconds: configuration.segmentDurationSeconds,
                    timeline: sessionTimeline
                )
                writer.onLevel = { [weak self] level in self?.updateLevel(microphone: level) }
                writer.onHealthEvent = { [weak self] event in self?.recordHealthEvent(event) }
                newMicWriter = writer

                let capture = MicrophoneCapture()
                capture.onHealthEvent = { [weak self] event in self?.recordHealthEvent(event) }
                try capture.start(deviceUID: configuration.microphoneDeviceUID, writer: writer)
                newMicCapture = capture
            }
        } catch {
            newMicCapture?.stop()
            newSysCapture?.stop()
            _ = newMicWriter?.finish(atTimelineSeconds: 0)
            _ = newSysWriter?.finish(atTimelineSeconds: 0)
            try? FileManager.default.removeItem(at: bundleDir)
            throw error
        }

        let token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Giga active audio recording"
        )

        lock.withLock {
            currentState = .recording
            timeline = sessionTimeline
            activeManifest = manifest
            activeBundleDir = bundleDir
            diagnostics = CaptureDiagnostics()
            micWriter = newMicWriter
            sysWriter = newSysWriter
            micCapture = newMicCapture
            sysCapture = newSysCapture
            currentLevels = (0, 0)
            activityToken = token
            diskCheckTicks = 0
            lastMicStallAlertHostTime = 0
            emittedSilenceHint = false
            startedAtHostTime = nowHostTime
        }

        RecordingPriorityCoordinator.shared.setCaptureActive(true)
        onStateChanged?(.recording)
        startWatchdogTimer()
        return id
    }

    public func pause() async throws {
        let context = lock.withLock { () -> (RecordingTimeline, CrashSafeSegmentWriter?, CrashSafeSegmentWriter?, MicrophoneCapture?, ProcessTapCapture?, SessionManifest?)? in
            guard currentState == .recording, let timeline else { return nil }
            currentState = .paused
            activeManifest?.state = .paused
            activeManifest?.lastUpdatedAt = Date()
            return (timeline, micWriter, sysWriter, micCapture, sysCapture, activeManifest)
        }
        guard let (timeline, mWriter, sWriter, mCap, sCap, manifest) = context else {
            throw RecorderEngineError.notRecording
        }

        let pauseHostTime = HostClock.now
        timeline.pause(at: pauseHostTime)
        let targetSeconds = timeline.effectiveSeconds(at: pauseHostTime)

        mCap?.setPaused(true)
        sCap?.setPaused(true)
        mWriter?.pause(atTimelineSeconds: targetSeconds)
        sWriter?.pause(atTimelineSeconds: targetSeconds)

        if var updatedManifest = manifest {
            updatedManifest.accumulatedPausedSeconds = timeline.accumulatedPausedSeconds
            updatedManifest.diagnostics = lock.withLock { diagnostics }
            try? store.saveSessionManifest(updatedManifest)
        }

        onLevels?(0, 0)
        onStateChanged?(.paused)
    }

    public func resume() async throws {
        let context = lock.withLock { () -> (RecordingTimeline, CrashSafeSegmentWriter?, CrashSafeSegmentWriter?, MicrophoneCapture?, ProcessTapCapture?, SessionManifest?)? in
            guard currentState == .paused, let timeline else { return nil }
            currentState = .recording
            activeManifest?.state = .recording
            activeManifest?.lastUpdatedAt = Date()
            return (timeline, micWriter, sysWriter, micCapture, sysCapture, activeManifest)
        }
        guard let (timeline, mWriter, sWriter, mCap, sCap, manifest) = context else {
            throw RecorderEngineError.notPaused
        }

        let resumeHostTime = HostClock.now
        timeline.resume(at: resumeHostTime)
        let targetSeconds = timeline.effectiveSeconds(at: resumeHostTime)

        mWriter?.resume(atTimelineSeconds: targetSeconds)
        sWriter?.resume(atTimelineSeconds: targetSeconds)
        mCap?.setPaused(false)
        sCap?.setPaused(false)

        if var updatedManifest = manifest {
            updatedManifest.accumulatedPausedSeconds = timeline.accumulatedPausedSeconds
            try? store.saveSessionManifest(updatedManifest)
        }

        onStateChanged?(.recording)
    }

    @discardableResult
    public func stop() async throws -> UUID? {
        let snapshot = lock.withLock { () -> StopSnapshot? in
            guard currentState == .recording || currentState == .paused,
                  let timeline,
                  let manifest = activeManifest,
                  let bundleDir = activeBundleDir else {
                return nil
            }
            currentState = .finalizing
            return StopSnapshot(
                timeline: timeline,
                manifest: manifest,
                bundleDir: bundleDir,
                micWriter: micWriter,
                sysWriter: sysWriter,
                micCapture: micCapture,
                sysCapture: sysCapture,
                token: activityToken
            )
        }
        guard let snapshot else { return nil }

        stopWatchdogTimer()
        onStateChanged?(.finalizing)
        onLevels?(0, 0)

        let stopHostTime = HostClock.now
        snapshot.micCapture?.stop()
        snapshot.sysCapture?.stop()

        let finalSeconds = snapshot.timeline.effectiveSeconds(at: stopHostTime)
        let micSummary = snapshot.micWriter?.finish(atTimelineSeconds: finalSeconds)
        let sysSummary = snapshot.sysWriter?.finish(atTimelineSeconds: finalSeconds)

        var finalDiagnostics = lock.withLock { diagnostics }
        if let micSummary {
            finalDiagnostics.droppedBuffersMic += micSummary.droppedBuffers
            finalDiagnostics.droppedFramesMic += micSummary.droppedFrames
            finalDiagnostics.writeErrorsMic += micSummary.writeErrors
        }
        if let sysSummary {
            finalDiagnostics.droppedBuffersSystem += sysSummary.droppedBuffers
            finalDiagnostics.droppedFramesSystem += sysSummary.droppedFrames
            finalDiagnostics.writeErrorsSystem += sysSummary.writeErrors
        }

        var updatedManifest = snapshot.manifest
        updatedManifest.state = .finalizing
        updatedManifest.accumulatedPausedSeconds = snapshot.timeline.accumulatedPausedSeconds
        updatedManifest.lastUpdatedAt = Date()
        updatedManifest.diagnostics = finalDiagnostics
        try? store.saveSessionManifest(updatedManifest)

        defer {
            if let token = snapshot.token {
                ProcessInfo.processInfo.endActivity(token)
            }
            lock.withLock {
                currentState = .idle
                timeline = nil
                activeManifest = nil
                activeBundleDir = nil
                micWriter = nil
                sysWriter = nil
                micCapture = nil
                sysCapture = nil
                activityToken = nil
            }
            RecordingPriorityCoordinator.shared.setCaptureActive(false)
            onStateChanged?(.idle)
        }

        let record = try finalizer.finalize(
            bundleDirectory: snapshot.bundleDir,
            manifest: updatedManifest,
            diagnostics: finalDiagnostics,
            wasRecovered: false
        )
        onRecordCommitted?(record)
        return record.id
    }

    private func updateLevel(microphone level: Float) {
        let pair = lock.withLock { () -> (mic: Float, sys: Float) in
            currentLevels.mic = level
            return currentLevels
        }
        onLevels?(pair.mic, pair.sys)
    }

    private func updateLevel(system level: Float) {
        let pair = lock.withLock { () -> (mic: Float, sys: Float) in
            currentLevels.sys = level
            return currentLevels
        }
        if lock.withLock({ micCapture == nil }) {
            onLevels?(pair.mic, pair.sys)
        }
    }

    private func recordHealthEvent(_ event: CaptureHealthEvent) {
        lock.withLock {
            switch event.kind {
            case .sourceInterrupted(let reason):
                if event.track == .microphone { diagnostics.deviceRebuildsMic += 1 }
                if event.track == .systemAudio { diagnostics.deviceRebuildsSystem += 1 }
                diagnostics.warnings.append(
                    RecordingWarning(timestamp: event.timestamp, source: event.track.rawValue, code: "source_interrupted", message: reason)
                )
            case .droppedBuffers(_, _, let reason):
                diagnostics.warnings.append(
                    RecordingWarning(timestamp: event.timestamp, source: event.track.rawValue, code: "dropped_buffers", message: reason)
                )
            case .writeError(let message):
                diagnostics.warnings.append(
                    RecordingWarning(timestamp: event.timestamp, source: event.track.rawValue, code: "write_error", message: message)
                )
            case .lowDiskSpace(_, let critical):
                let code = critical ? "disk_critical" : "disk_warning"
                diagnostics.warnings.append(
                    RecordingWarning(timestamp: event.timestamp, source: "disk", code: code, message: "Low disk space during recording.")
                )
            case .sourceRecovered, .silenceHint:
                break
            }
        }
        emitHealthEvent(event)
    }

    private func emitHealthEvent(_ event: CaptureHealthEvent) {
        onHealthEvent?(event)
    }

    private func startWatchdogTimer() {
        stopWatchdogTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5))
        timer.setEventHandler { [weak self] in
            self?.runWatchdogTick()
        }
        lock.withLock { watchdogTimer = timer }
        timer.resume()
    }

    private func stopWatchdogTimer() {
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            defer { watchdogTimer = nil }
            return watchdogTimer
        }
        timer?.cancel()
    }

    private func runWatchdogTick() {
        let snapshot = lock.withLock { () -> WatchdogSnapshot? in
            guard currentState == .recording else { return nil }
            diskCheckTicks += 1
            return WatchdogSnapshot(
                micCapture: micCapture,
                sysCapture: sysCapture,
                sysWriter: sysWriter,
                manifest: activeManifest,
                timeline: timeline,
                ticks: diskCheckTicks,
                startedAtHostTime: startedAtHostTime,
                lastMicAlert: lastMicStallAlertHostTime,
                emittedSilenceHint: emittedSilenceHint
            )
        }
        guard let snapshot else { return }

        checkMicrophoneHealth(snapshot)
        checkSystemSilenceHint(snapshot)

        if snapshot.ticks % 2 == 0 {
            checkLiveDiskSpace()
        }

        if var manifest = snapshot.manifest, let timeline = snapshot.timeline {
            manifest.accumulatedPausedSeconds = timeline.accumulatedPausedSeconds
            manifest.lastUpdatedAt = Date()
            manifest.diagnostics = lock.withLock { diagnostics }
            try? store.saveSessionManifest(manifest)
        }
    }

    private func checkMicrophoneHealth(_ snapshot: WatchdogSnapshot) {
        guard let mic = snapshot.micCapture else { return }
        let last = mic.lastBufferTimestamp
        let reference = last > 0 ? last : snapshot.startedAtHostTime
        let silentSeconds = HostClock.seconds(from: reference, to: HostClock.now)
        guard silentSeconds > 5.0 else { return }

        let sinceLastAlert = HostClock.seconds(from: snapshot.lastMicAlert, to: HostClock.now)
        guard snapshot.lastMicAlert == 0 || sinceLastAlert >= 15.0 else { return }

        lock.withLock { lastMicStallAlertHostTime = HostClock.now }
        recordHealthEvent(
            CaptureHealthEvent(
                track: .microphone,
                kind: .sourceInterrupted(reason: "Microphone stopped delivering audio buffers for \(Int(silentSeconds))s.")
            )
        )
    }

    private func checkSystemSilenceHint(_ snapshot: WatchdogSnapshot) {
        guard !snapshot.emittedSilenceHint,
              let sysWriter = snapshot.sysWriter,
              snapshot.ticks >= 2 else {
            return
        }
        let peak = sysWriter.takePeakLevel()
        if peak <= 0.0001 {
            lock.withLock { emittedSilenceHint = true }
            emitHealthEvent(
                CaptureHealthEvent(
                    track: .systemAudio,
                    kind: .silenceHint(
                        message: "System audio is currently silent. If audio is playing, verify System Audio Recording permission in System Settings."
                    )
                )
            )
        }
    }

    private func checkLiveDiskSpace() {
        guard let result = try? diskMonitor.checkDuringRecording(at: store.rootDirectory) else { return }
        switch result {
        case .ok:
            break
        case .warning(let bytes, _):
            recordHealthEvent(
                CaptureHealthEvent(track: .systemAudio, kind: .lowDiskSpace(availableBytes: bytes, critical: false))
            )
        case .critical(let bytes, _):
            recordHealthEvent(
                CaptureHealthEvent(track: .systemAudio, kind: .lowDiskSpace(availableBytes: bytes, critical: true))
            )
            Task { [weak self] in
                _ = try? await self?.stop()
            }
        }
    }
}

private struct StopSnapshot {
    let timeline: RecordingTimeline
    let manifest: SessionManifest
    let bundleDir: URL
    let micWriter: CrashSafeSegmentWriter?
    let sysWriter: CrashSafeSegmentWriter?
    let micCapture: MicrophoneCapture?
    let sysCapture: ProcessTapCapture?
    let token: NSObjectProtocol?
}

private struct WatchdogSnapshot {
    let micCapture: MicrophoneCapture?
    let sysCapture: ProcessTapCapture?
    let sysWriter: CrashSafeSegmentWriter?
    let manifest: SessionManifest?
    let timeline: RecordingTimeline?
    let ticks: Int
    let startedAtHostTime: UInt64
    let lastMicAlert: UInt64
    let emittedSilenceHint: Bool
}
