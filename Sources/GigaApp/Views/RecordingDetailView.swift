import SwiftUI

import GigaCore
import GigaTranscription

public struct RecordingDetailView: View {
    public let record: RecordingRecord
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var playback: AudioPlaybackController

    @State private var isEditingTitle = false
    @State private var editedTitle = ""
    @State private var showDeleteConfirmation = false

    public init(
        record: RecordingRecord,
        coordinator: AppCoordinator,
        playback: AudioPlaybackController
    ) {
        self.record = record
        self.coordinator = coordinator
        self.playback = playback
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                Divider()
                if record.status == .finalizationFailed {
                    finalizationFailedBanner
                } else {
                    playbackSection
                }
                actionsSection
                transcriptSection
                diagnosticsSection
            }
            .padding(20)
        }
        .onChange(of: record.id) { _, _ in
            isEditingTitle = false
            editedTitle = record.title
        }
        .confirmationDialog(
            "Delete \"\(record.title)\"?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                coordinator.deleteRecording(id: record.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The recording bundle and its audio files will be moved to the Trash.")
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isEditingTitle {
                HStack {
                    TextField("Recording title", text: $editedTitle)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { commitRename() }
                    Button("Save") { commitRename() }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { isEditingTitle = false }
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.title)
                        .font(.title2.weight(.semibold))
                    Button {
                        editedTitle = record.title
                        isEditingTitle = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Rename recording")
                }
            }

            HStack(spacing: 12) {
                Label(record.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                Label(TimeFormatter.formatHMS(record.durationSeconds), systemImage: "clock")
                Label(TimeFormatter.formatByteCount(record.totalSizeBytes), systemImage: "internaldrive")
                Label(record.origin == .recorded ? "Recorded" : "Imported", systemImage: record.origin == .recorded ? "mic" : "square.and.arrow.down")
                if record.wasRecovered {
                    Text("Recovered")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private var finalizationFailedBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Finalization Incomplete — Raw Audio Preserved", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text(record.lastError ?? "An error occurred while encoding finalized AAC files. Raw staging PCM segments were retained safely.")
                .font(.callout)
            Button("Retry Finalization") {
                coordinator.retryFinalization(for: record.id)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Playback")
                    .font(.headline)
                Spacer()
                if playback.availableTracks.count > 1 {
                    Picker("Track", selection: Binding(
                        get: { playback.selectedTrack },
                        set: { playback.selectTrack($0) }
                    )) {
                        ForEach(playback.availableTracks) { track in
                            Text(track.rawValue).tag(track)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                }
            }

            HStack(spacing: 12) {
                Button {
                    playback.togglePlayPause()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderedProminent)
                .disabled(playback.duration <= 0)

                Text(TimeFormatter.formatHMS(playback.currentTime))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)

                Slider(
                    value: Binding(
                        get: { playback.currentTime },
                        set: { playback.seek(to: $0) }
                    ),
                    in: 0...max(0.01, playback.duration)
                )

                Text(TimeFormatter.formatHMS(playback.duration))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)

                Picker("Speed", selection: $playback.playbackRate) {
                    Text("1.0x").tag(Float(1.0))
                    Text("1.25x").tag(Float(1.25))
                    Text("1.5x").tag(Float(1.5))
                    Text("2.0x").tag(Float(2.0))
                }
                .frame(width: 80)
            }

            if let error = playback.playbackError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var actionsSection: some View {
        HStack(spacing: 10) {
            Menu {
                if record.origin == .recorded {
                    Button("Mixed Audio (.m4a)") {
                        coordinator.exportRecording(record, format: .mixedM4A)
                    }
                    Button("Mixed Audio (.wav)") {
                        coordinator.exportRecording(record, format: .mixedWAV)
                    }
                    if record.tracks.microphoneRelativePath != nil || record.tracks.systemRelativePath != nil {
                        Button("Separate Original Tracks (.m4a)") {
                            coordinator.exportRecording(record, format: .separateTracks)
                        }
                    }
                } else {
                    Button("Original Imported File") {
                        coordinator.exportRecording(record, format: .originalImport)
                    }
                    Button("Convert to WAV (.wav)") {
                        coordinator.exportRecording(record, format: .mixedWAV)
                    }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(record.status != .ready)

            Button {
                editedTitle = record.title
                isEditingTitle = true
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Spacer()

            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var diagnosticsSection: some View {
        GroupBox("Audio & Capture Details") {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Format", value: record.tracks.formatDescription)
                LabeledContent("Sample Rate", value: "\(record.tracks.sampleRate) Hz")
                if record.origin == .recorded {
                    LabeledContent(
                        "Dropped Buffers",
                        value: "Mic: \(record.diagnostics.droppedBuffersMic), System: \(record.diagnostics.droppedBuffersSystem)"
                    )
                    LabeledContent(
                        "Write Errors",
                        value: "Mic: \(record.diagnostics.writeErrorsMic), System: \(record.diagnostics.writeErrorsSystem)"
                    )
                    if record.diagnostics.deviceRebuildsMic + record.diagnostics.deviceRebuildsSystem > 0 {
                        LabeledContent(
                            "Device Recoveries",
                            value: "Mic: \(record.diagnostics.deviceRebuildsMic), System: \(record.diagnostics.deviceRebuildsSystem)"
                        )
                    }
                }

                if !record.diagnostics.warnings.isEmpty {
                    Divider()
                    Text("Warnings")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(record.diagnostics.warnings) { warning in
                        Text("• [\(warning.source)] \(warning.message)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    private var transcriptSection: some View {
        TranscriptSectionView(
            record: record,
            coordinator: coordinator,
            playback: playback,
            jobState: coordinator.transcriptionStates[record.id] ?? .idle,
            transcript: coordinator.transcripts[record.id]
        )
    }

    private func commitRename() {
        coordinator.renameRecording(id: record.id, to: editedTitle)
        isEditingTitle = false
    }
}

private struct TranscriptSectionView: View {
    let record: RecordingRecord
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var playback: AudioPlaybackController
    let jobState: TranscriptionJobState
    let transcript: TranscriptDocument?

    @State private var selectedLanguageMode: TranscriptionLanguageMode?

    private var activeLanguageMode: TranscriptionLanguageMode {
        selectedLanguageMode ?? coordinator.settings.transcriptionLanguageMode
    }

    var body: some View {
        GroupBox("Offline Transcription (Whisper.cpp Metal)") {
            VStack(alignment: .leading, spacing: 12) {
                controlsRow
                statusBanner
                transcriptContent
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 10) {
            Picker("Language", selection: Binding(
                get: { activeLanguageMode },
                set: { selectedLanguageMode = $0 }
            )) {
                ForEach(TranscriptionLanguageMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .frame(maxWidth: 230)
            .disabled(jobState.isInFlight)

            Button {
                coordinator.startTranscription(for: record, languageMode: activeLanguageMode)
            } label: {
                Label(primaryButtonTitle, systemImage: "waveform.and.magnifyingglass")
            }
            .buttonStyle(.borderedProminent)
            .disabled(record.status != .ready || jobState.isInFlight || isDownloadingRequiredModels)

            if let transcript {
                Menu {
                    ForEach(TranscriptExportFormat.allCases) { format in
                        Button(format.displayName) {
                            coordinator.exportTranscript(transcript, title: record.title, format: format)
                        }
                    }
                } label: {
                    Label("Export Transcript", systemImage: "square.and.arrow.up")
                }
            }

            Spacer()
        }
    }

    private var primaryButtonTitle: String {
        if !coordinator.areRequiredTranscriptionModelsInstalled() {
            return "Download Model & Transcribe"
        }
        return transcript == nil ? "Transcribe" : "Re-transcribe"
    }

    private var isDownloadingRequiredModels: Bool {
        coordinator.modelDownloadProgress[coordinator.settings.selectedWhisperModelID] != nil
            || coordinator.modelDownloadProgress[ModelCatalog.sileroVADv6_2_0.id] != nil
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let pct = coordinator.modelDownloadProgress[coordinator.settings.selectedWhisperModelID]
            ?? coordinator.modelDownloadProgress[ModelCatalog.sileroVADv6_2_0.id] {
            HStack(spacing: 10) {
                ProgressView(value: pct, total: 1.0)
                Text("Downloading model (\(Int((pct * 100).rounded()))%)...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            switch jobState {
            case .queued:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Queued for offline transcription...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { coordinator.cancelTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .deferredForRecording:
                HStack {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Paused while active recording is in progress. Will resume automatically when recording stops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { coordinator.cancelTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .preparingAudio:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Converting audio to 16 kHz mono WAV (non-destructive)...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { coordinator.cancelTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .transcribing(let progress):
                HStack(spacing: 10) {
                    ProgressView(value: progress, total: 1.0)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                    Button("Cancel") { coordinator.cancelTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .cancelled:
                HStack {
                    Text("Transcription cancelled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { coordinator.retryTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .failed(let reason):
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Retry") { coordinator.retryTranscription(for: record.id) }
                        .controlSize(.small)
                }
            case .idle, .completed:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var transcriptContent: some View {
        if let transcript {
            if transcript.segments.isEmpty {
                Text("No speech detected in audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Model: \(transcript.modelId) • Languages: \(transcript.detectedLanguages.joined(separator: ", ")) • \(transcript.segments.count) segments")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    ForEach(transcript.segments) { segment in
                        Button {
                            playback.seek(to: Double(segment.startMs) / 1000.0)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(TimeFormatter.formatHMS(Double(segment.startMs) / 1000.0))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 66, alignment: .leading)

                                Text(segment.language.uppercased())
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))

                                Text(segment.text)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if !jobState.isInFlight {
            Text("Click Transcribe to generate an offline timestamped transcript (supports Indonesian, English, and mixed conversations).")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
