import SwiftUI

import GigaCore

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
                diagnosticsSection
                transcriptPlaceholderSection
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

    private var transcriptPlaceholderSection: some View {
        GroupBox("Offline Transcription (Milestone 2)") {
            HStack {
                Image(systemName: "text.alignleft")
                    .foregroundStyle(.secondary)
                Text("Offline Whisper transcription (Metal + Large-v3-turbo Q8_0) will appear here in Milestone 2.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 6)
        }
    }

    private func commitRename() {
        coordinator.renameRecording(id: record.id, to: editedTitle)
        isEditingTitle = false
    }
}
