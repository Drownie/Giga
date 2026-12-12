import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

import GigaCapture
import GigaCore
import GigaTranscription

public enum GigaTab: String, CaseIterable, Identifiable {
    case recording = "Recording"
    case settings = "Settings"

    public var id: String { rawValue }
}

public struct ActiveBannerAlert: Identifiable, Equatable {
    public enum Severity: Equatable {
        case info
        case warning
        case error
    }

    public let id: String
    public let severity: Severity
    public let message: String
    public let opensSettingsPane: AudioPermissions.SettingsPane?

    public init(
        id: String,
        severity: Severity,
        message: String,
        opensSettingsPane: AudioPermissions.SettingsPane? = nil
    ) {
        self.id = id
        self.severity = severity
        self.message = message
        self.opensSettingsPane = opensSettingsPane
    }
}

@MainActor
public final class AppCoordinator: ObservableObject {
    @Published public var selectedTab: GigaTab = .recording
    @Published public var recordings: [RecordingRecord] = []
    @Published public var selectedRecordingID: UUID? {
        didSet {
            syncPlaybackSelection()
        }
    }

    @Published public private(set) var captureState: CaptureState = .idle
    @Published public private(set) var elapsedSeconds: TimeInterval = 0
    @Published public private(set) var micLevel: Float = 0
    @Published public private(set) var systemLevel: Float = 0
    @Published public private(set) var banners: [ActiveBannerAlert] = []
    @Published public private(set) var availableInputDevices: [AudioInputDevice] = []
    @Published public private(set) var microphonePermission: AudioPermissions.Status = .notDetermined
    @Published public private(set) var startStopShortcutStatus: ShortcutRegistrationStatus = .disabled
    @Published public private(set) var pauseResumeShortcutStatus: ShortcutRegistrationStatus = .disabled
    @Published public private(set) var transcriptionStates: [UUID: TranscriptionJobState] = [:]
    @Published public private(set) var transcripts: [UUID: TranscriptDocument] = [:]
    @Published public private(set) var installedModelIDs: Set<String> = []
    @Published public private(set) var modelDownloadProgress: [String: Double] = [:]
    @Published public private(set) var modelErrors: [String: String] = [:]
    @Published public var settings: AppSettings

    public let store: RecordingStore
    public let playback: AudioPlaybackController
    public let modelManager: ModelManager
    public let transcriptionService: TranscriptionService

    private let settingsStore: SettingsStore
    private let importer: AudioImporter
    private let exporter: RecordingExporter
    private let recoveryService: CrashRecoveryService
    private let recorder: AudioRecorderEngine
    private let shortcutManager: GlobalShortcutManager

    private var elapsedTimer: Timer?
    private var openWindowHandler: (() -> Void)?
    private var areShortcutsSuspended = false
    private var cancellables: Set<AnyCancellable> = []

    public init(
        store: RecordingStore = RecordingStore(),
        settingsStore: SettingsStore = SettingsStore(),
        modelManager: ModelManager = ModelManager()
    ) {
        self.store = store
        self.settingsStore = settingsStore
        self.modelManager = modelManager
        self.importer = AudioImporter(store: store)
        self.exporter = RecordingExporter(store: store)
        self.recoveryService = CrashRecoveryService(store: store)
        self.recorder = AudioRecorderEngine(store: store)
        self.playback = AudioPlaybackController(store: store)
        self.transcriptionService = TranscriptionService(store: store, modelManager: modelManager)
        self.shortcutManager = GlobalShortcutManager()
        self.settings = settingsStore.load()

        wireCallbacks()
        refreshEnvironmentState()
        refreshInstalledModels()
        runStartupCrashRecovery()
        reloadRecordings()
        applyShortcuts()
    }

    public var selectedRecording: RecordingRecord? {
        recordings.first { $0.id == selectedRecordingID }
    }

    public func setOpenWindowHandler(_ handler: @escaping () -> Void) {
        openWindowHandler = handler
    }

    public func openMainWindowToRecordingTab() {
        selectedTab = .recording
        openWindowHandler?()
    }

    public func refreshEnvironmentState() {
        availableInputDevices = AudioDevices.inputs()
        microphonePermission = AudioPermissions.microphoneStatus
    }

    public func reloadRecordings() {
        do {
            recordings = try store.loadAll()
            if selectedRecordingID == nil || !recordings.contains(where: { $0.id == selectedRecordingID }) {
                selectedRecordingID = recordings.first?.id
            } else {
                syncPlaybackSelection()
            }
        } catch {
            addBanner(
                ActiveBannerAlert(
                    id: "load_error",
                    severity: .error,
                    message: "Failed to load recordings: \(error.localizedDescription)"
                )
            )
        }
    }

    public func toggleStartStop() {
        Task {
            switch captureState {
            case .idle:
                await startRecording()
            case .recording, .paused:
                await stopRecording()
            case .finalizing:
                break
            }
        }
    }

    public func togglePauseResume() {
        Task {
            switch captureState {
            case .recording:
                await pauseRecording()
            case .paused:
                await resumeRecording()
            case .idle, .finalizing:
                break
            }
        }
    }

    public func startRecording() async {
        guard captureState == .idle else { return }
        clearTransientCaptureBanners()

        let config = CaptureSessionConfiguration(
            captureMicrophone: settings.captureMicrophone,
            captureSystemAudio: settings.captureSystemAudio,
            microphoneDeviceUID: settings.preferredMicrophoneUID,
            sampleRate: 48_000,
            segmentDurationSeconds: 60
        )
        let title = TimeFormatter.defaultRecordingTitle()

        do {
            _ = try await recorder.start(configuration: config, title: title)
            refreshEnvironmentState()
        } catch {
            refreshEnvironmentState()
            let pane: AudioPermissions.SettingsPane? = (error as? MicrophoneCaptureError == .permissionDenied)
                ? .microphone
                : nil
            addBanner(
                ActiveBannerAlert(
                    id: "start_error",
                    severity: .error,
                    message: error.localizedDescription,
                    opensSettingsPane: pane
                )
            )
        }
    }

    public func pauseRecording() async {
        guard captureState == .recording else { return }
        do {
            try await recorder.pause()
        } catch {
            addBanner(ActiveBannerAlert(id: "pause_error", severity: .error, message: error.localizedDescription))
        }
    }

    public func resumeRecording() async {
        guard captureState == .paused else { return }
        do {
            try await recorder.resume()
        } catch {
            addBanner(ActiveBannerAlert(id: "resume_error", severity: .error, message: error.localizedDescription))
        }
    }

    @discardableResult
    public func stopRecording() async -> Bool {
        guard captureState == .recording || captureState == .paused else { return false }
        do {
            let committedID = try await recorder.stop()
            reloadRecordings()
            if let committedID {
                selectedRecordingID = committedID
            }
            return true
        } catch {
            reloadRecordings()
            addBanner(
                ActiveBannerAlert(
                    id: "finalize_error",
                    severity: .error,
                    message: "Finalization failed — raw audio staging files were preserved so you can retry: \(error.localizedDescription)"
                )
            )
            return false
        }
    }

    public func retryFinalization(for id: UUID) {
        Task {
            do {
                let record = try recoveryService.retryFinalization(for: id)
                reloadRecordings()
                selectedRecordingID = record.id
                dismissBanner(id: "finalize_error")
            } catch {
                addBanner(
                    ActiveBannerAlert(
                        id: "finalize_error",
                        severity: .error,
                        message: "Retry finalization failed (staging preserved): \(error.localizedDescription)"
                    )
                )
            }
        }
    }

    public func setRecordingUtilityEnabled(_ enabled: Bool) {
        var updated = settings
        updated.isRecordingUtilityEnabled = enabled
        updateSettings(updated)
    }

    public func updateSettings(_ updated: AppSettings) {
        do {
            try settingsStore.save(updated)
            settings = updated
            applyShortcuts()
            dismissBanner(id: "settings_error")
        } catch {
            addBanner(
                ActiveBannerAlert(
                    id: "settings_error",
                    severity: .warning,
                    message: error.localizedDescription
                )
            )
        }
    }

    public func setShortcutsSuspended(_ suspended: Bool) {
        areShortcutsSuspended = suspended
        let statuses = shortcutManager.setSuspended(suspended, settings: settings)
        updateShortcutStatuses(statuses)
    }

    public func reapplyShortcuts() {
        applyShortcuts()
    }

    private func applyShortcuts() {
        let statuses = shortcutManager.apply(settings: settings)
        updateShortcutStatuses(statuses)
    }

    private func updateShortcutStatuses(_ statuses: (startStop: ShortcutRegistrationStatus, pauseResume: ShortcutRegistrationStatus)) {
        startStopShortcutStatus = statuses.startStop
        pauseResumeShortcutStatus = statuses.pauseResume

        guard settings.isRecordingUtilityEnabled, !areShortcutsSuspended else {
            dismissBanner(id: "shortcut_registration")
            return
        }

        let failures: [String] = [statuses.startStop, statuses.pauseResume].compactMap { status in
            if case .failed(let message) = status { return message }
            return nil
        }
        if let firstFailure = failures.first {
            addBanner(
                ActiveBannerAlert(
                    id: "shortcut_registration",
                    severity: .warning,
                    message: firstFailure
                )
            )
        } else {
            dismissBanner(id: "shortcut_registration")
        }
    }

    public func renameRecording(id: UUID, to newTitle: String) {
        do {
            _ = try store.rename(id: id, newTitle: newTitle)
            reloadRecordings()
        } catch {
            addBanner(ActiveBannerAlert(id: "rename_error", severity: .warning, message: error.localizedDescription))
        }
    }

    public func deleteRecording(id: UUID) {
        transcriptionService.cancel(recordingID: id)
        transcripts.removeValue(forKey: id)
        if playback.loadedRecordingID == id {
            playback.stop()
        }
        do {
            try store.delete(id: id)
            reloadRecordings()
        } catch {
            addBanner(ActiveBannerAlert(id: "delete_error", severity: .error, message: error.localizedDescription))
        }
    }

    public func refreshInstalledModels() {
        installedModelIDs = Set(ModelCatalog.allModels.filter { modelManager.isInstalled($0) }.map(\.id))
    }

    public func areRequiredTranscriptionModelsInstalled() -> Bool {
        guard let selectedSpec = ModelCatalog.spec(for: settings.selectedWhisperModelID),
              installedModelIDs.contains(selectedSpec.id) else {
            return false
        }
        if settings.transcriptionStrategy != .standard {
            return installedModelIDs.contains(ModelCatalog.sileroVADv6_2_0.id)
        }
        return true
    }

    public func startTranscription(for record: RecordingRecord, languageMode: TranscriptionLanguageMode? = nil) {
        let mode = languageMode ?? settings.transcriptionLanguageMode
        if areRequiredTranscriptionModelsInstalled() {
            transcriptionService.enqueue(
                record: record,
                modelID: settings.selectedWhisperModelID,
                languageMode: mode,
                strategy: settings.transcriptionStrategy
            )
            return
        }

        Task {
            if let modelSpec = ModelCatalog.spec(for: settings.selectedWhisperModelID),
               !installedModelIDs.contains(modelSpec.id) {
                let ok = await downloadModelSync(modelSpec)
                guard ok else { return }
            }
            if settings.transcriptionStrategy != .standard,
               !installedModelIDs.contains(ModelCatalog.sileroVADv6_2_0.id) {
                let ok = await downloadModelSync(ModelCatalog.sileroVADv6_2_0)
                guard ok else { return }
            }
            transcriptionService.enqueue(
                record: record,
                modelID: settings.selectedWhisperModelID,
                languageMode: mode,
                strategy: settings.transcriptionStrategy
            )
        }
    }

    public func cancelTranscription(for id: UUID) {
        transcriptionService.cancel(recordingID: id)
    }

    public func retryTranscription(for id: UUID) {
        transcriptionService.retry(recordingID: id)
    }

    public func downloadModel(_ spec: WhisperModelSpec) {
        Task {
            _ = await downloadModelSync(spec)
        }
    }

    public func cancelModelDownload(_ spec: WhisperModelSpec) {
        modelManager.cancelDownload(modelID: spec.id)
        modelDownloadProgress.removeValue(forKey: spec.id)
    }

    public func deleteModel(_ spec: WhisperModelSpec) {
        do {
            try modelManager.deleteModel(spec)
            modelErrors.removeValue(forKey: spec.id)
            refreshInstalledModels()
        } catch {
            modelErrors[spec.id] = error.localizedDescription
        }
    }

    public func revealModelsFolder() {
        try? modelManager.ensureModelsDirectory()
        NSWorkspace.shared.activateFileViewerSelecting([modelManager.modelsDirectory])
    }

    public func exportTranscript(_ transcript: TranscriptDocument, title: String, format: TranscriptExportFormat) {
        let safeTitle = sanitizedFileName(title)
        let panel = NSSavePanel()
        panel.title = "Export Transcript"
        panel.nameFieldStringValue = "\(safeTitle).\(format.fileExtension)"
        if let utType = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [utType]
        }
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            try TranscriptExporter.export(transcript, format: format, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            addBanner(
                ActiveBannerAlert(
                    id: "transcript_export_error",
                    severity: .error,
                    message: "Transcript export failed: \(error.localizedDescription)"
                )
            )
        }
    }

    @discardableResult
    private func downloadModelSync(_ spec: WhisperModelSpec) async -> Bool {
        guard modelDownloadProgress[spec.id] == nil else { return false }
        modelErrors.removeValue(forKey: spec.id)
        modelDownloadProgress[spec.id] = 0.0
        do {
            _ = try await modelManager.download(spec) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.modelDownloadProgress[spec.id] = progress
                }
            }
            modelDownloadProgress.removeValue(forKey: spec.id)
            refreshInstalledModels()
            return true
        } catch {
            modelDownloadProgress.removeValue(forKey: spec.id)
            if (error as? ModelManagerError).map({
                if case .downloadCancelled = $0 { return true }
                return false
            }) != true {
                modelErrors[spec.id] = error.localizedDescription
            }
            refreshInstalledModels()
            return false
        }
    }

    public func importAudioWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Audio File"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .wav, .mp3]

        guard panel.runModal() == .OK else { return }
        importAudioFiles(urls: panel.urls)
    }

    public func importAudioFiles(urls: [URL]) {
        Task {
            var lastImportedID: UUID?
            for url in urls {
                do {
                    let record = try await importer.importAudio(from: url)
                    lastImportedID = record.id
                } catch {
                    addBanner(
                        ActiveBannerAlert(
                            id: "import_error_\(url.lastPathComponent)",
                            severity: .warning,
                            message: "Import failed for \(url.lastPathComponent): \(error.localizedDescription)"
                        )
                    )
                }
            }
            reloadRecordings()
            if let lastImportedID {
                selectedRecordingID = lastImportedID
            }
        }
    }

    public func exportRecording(_ record: RecordingRecord, format: RecordingExportFormat) {
        let safeTitle = sanitizedFileName(record.title)

        switch format {
        case .mixedM4A, .mixedWAV, .originalImport:
            let panel = NSSavePanel()
            panel.title = "Export Audio"
            let ext: String
            switch format {
            case .mixedM4A: ext = "m4a"
            case .mixedWAV: ext = "wav"
            case .originalImport:
                ext = store.fileURL(for: record.id, relativePath: record.tracks.originalRelativePath)?.pathExtension ?? "m4a"
            case .separateTracks:
                ext = "m4a"
            }
            panel.nameFieldStringValue = "\(safeTitle).\(ext)"
            if let type = UTType(filenameExtension: ext) {
                panel.allowedContentTypes = [type]
            }
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            runExport(record: record, format: format, destination: dest)

        case .separateTracks:
            let panel = NSOpenPanel()
            panel.title = "Select Destination Folder for Separate Tracks"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let targetFolder = folder.appendingPathComponent("\(safeTitle) - Tracks", isDirectory: true)
            runExport(record: record, format: .separateTracks, destination: targetFolder)
        }
    }

    public func dismissBanner(id: String) {
        banners.removeAll { $0.id == id }
    }

    public func openSystemSettings(pane: AudioPermissions.SettingsPane) {
        NSWorkspace.shared.open(AudioPermissions.settingsURL(for: pane))
    }

    public func revealRecordingsFolder() {
        try? store.ensureRootDirectory()
        NSWorkspace.shared.activateFileViewerSelecting([store.rootDirectory])
    }

    private func runExport(record: RecordingRecord, format: RecordingExportFormat, destination: URL) {
        do {
            try exporter.export(record: record, format: format, to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            addBanner(
                ActiveBannerAlert(
                    id: "export_error",
                    severity: .error,
                    message: "Export failed: \(error.localizedDescription)"
                )
            )
        }
    }

    private func runStartupCrashRecovery() {
        do {
            let report = try recoveryService.recoverPendingRecordings()
            if !report.recoveredRecordIds.isEmpty {
                addBanner(
                    ActiveBannerAlert(
                        id: "recovered_notice",
                        severity: .info,
                        message: "Recovered \(report.recoveredRecordIds.count) interrupted recording(s) from previous session."
                    )
                )
            }
            if !report.failedRecordIds.isEmpty {
                addBanner(
                    ActiveBannerAlert(
                        id: "recovery_failed_notice",
                        severity: .error,
                        message: "Some interrupted recordings could not finalize automatically; staging files are preserved for manual retry."
                    )
                )
            }
        } catch {
            addBanner(
                ActiveBannerAlert(
                    id: "recovery_scan_error",
                    severity: .warning,
                    message: "Crash recovery check encountered an error: \(error.localizedDescription)"
                )
            )
        }
    }

    private func wireCallbacks() {
        shortcutManager.onStartStopTriggered = { [weak self] in
            self?.toggleStartStop()
        }
        shortcutManager.onPauseResumeTriggered = { [weak self] in
            self?.togglePauseResume()
        }

        recorder.onStateChanged = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.captureState = newState
                self.updateElapsedTimer(for: newState)
            }
        }

        recorder.onLevels = { [weak self] mic, sys in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.micLevel = mic
                self.systemLevel = sys
            }
        }

        recorder.onHealthEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleHealthEvent(event)
            }
        }

        recorder.onRecordCommitted = { [weak self] record in
            Task { @MainActor [weak self] in
                self?.reloadRecordings()
                self?.selectedRecordingID = record.id
            }
        }

        transcriptionService.$jobStates
            .receive(on: RunLoop.main)
            .sink { [weak self] states in
                self?.transcriptionStates = states
            }
            .store(in: &cancellables)

        transcriptionService.onTranscriptSaved = { [weak self] updatedRecord, document in
            guard let self else { return }
            self.transcripts[updatedRecord.id] = document
            self.reloadRecordings()
        }
    }

    private func handleHealthEvent(_ event: CaptureHealthEvent) {
        switch event.kind {
        case .sourceInterrupted(let reason):
            addBanner(
                ActiveBannerAlert(
                    id: "source_\(event.track.rawValue)",
                    severity: .warning,
                    message: reason
                )
            )
        case .sourceRecovered:
            dismissBanner(id: "source_\(event.track.rawValue)")
        case .droppedBuffers(_, _, let reason):
            addBanner(
                ActiveBannerAlert(
                    id: "dropped_\(event.track.rawValue)",
                    severity: .warning,
                    message: reason
                )
            )
        case .writeError(let message):
            addBanner(
                ActiveBannerAlert(
                    id: "write_\(event.track.rawValue)",
                    severity: .error,
                    message: message
                )
            )
        case .silenceHint(let message):
            addBanner(
                ActiveBannerAlert(
                    id: "silence_hint",
                    severity: .info,
                    message: message,
                    opensSettingsPane: .systemAudio
                )
            )
        case .lowDiskSpace(let available, let critical):
            let freeStr = TimeFormatter.formatByteCount(available)
            addBanner(
                ActiveBannerAlert(
                    id: "disk_space",
                    severity: critical ? .error : .warning,
                    message: critical
                        ? "Critically low disk space (\(freeStr) free). Stopping recording to preserve captured audio."
                        : "Low disk space (\(freeStr) free). Free space to continue long recordings safely."
                )
            )
        }
    }

    private func updateElapsedTimer(for state: CaptureState) {
        elapsedTimer?.invalidate()
        elapsedTimer = nil

        switch state {
        case .idle:
            elapsedSeconds = 0
            micLevel = 0
            systemLevel = 0
        case .paused:
            elapsedSeconds = recorder.elapsedSeconds
            micLevel = 0
            systemLevel = 0
        case .finalizing:
            elapsedSeconds = recorder.elapsedSeconds
            micLevel = 0
            systemLevel = 0
        case .recording:
            elapsedSeconds = recorder.elapsedSeconds
            elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.captureState == .recording else { return }
                    self.elapsedSeconds = self.recorder.elapsedSeconds
                }
            }
        }
    }

    private func syncPlaybackSelection() {
        playback.load(record: selectedRecording)
        if let selected = selectedRecording,
           selected.transcriptPath != nil,
           transcripts[selected.id] == nil,
           let loaded = try? store.loadTranscript(for: selected.id) {
            transcripts[selected.id] = loaded
        }
    }

    private func addBanner(_ banner: ActiveBannerAlert) {
        if let idx = banners.firstIndex(where: { $0.id == banner.id }) {
            banners[idx] = banner
        } else {
            banners.insert(banner, at: 0)
        }
    }

    private func clearTransientCaptureBanners() {
        let prefixes = ["start_error", "pause_error", "resume_error", "finalize_error", "source_", "dropped_", "write_", "silence_hint", "disk_space"]
        banners.removeAll { alert in
            prefixes.contains { alert.id.hasPrefix($0) }
        }
    }

    private func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = name.components(separatedBy: invalid)
        let joined = parts.joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? "Giga Recording" : joined
    }
}
