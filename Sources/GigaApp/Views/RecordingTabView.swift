import SwiftUI
import UniformTypeIdentifiers

import GigaCapture
import GigaCore
import GigaTranscription

public struct RecordingTabView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @State private var search = ""
    @State private var isDropTargeted = false

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 0) {
            if coordinator.captureState != .idle {
                captureControlBar
                Divider()
            }
            bannersSection
            contentSplitView
        }
    }

    private var captureControlBar: some View {
        HStack(spacing: 12) {
                statusPill
                if coordinator.captureState != .idle {
                    Text(TimeFormatter.formatHMS(coordinator.elapsedSeconds))
                    .font(.system(size: 24, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Elapsed time")
                    .accessibilityValue(TimeFormatter.formatHMS(coordinator.elapsedSeconds))
                }
                if coordinator.captureState == .recording || coordinator.captureState == .paused {
                    levelMeters
                }
                Spacer(minLength: 8)
                captureButton

                if coordinator.captureState == .recording || coordinator.captureState == .paused {
                    Button {
                        coordinator.togglePauseResume()
                    } label: {
                        Label(
                            coordinator.captureState == .paused ? "Resume" : "Pause",
                            systemImage: coordinator.captureState == .paused ? "play.fill" : "pause.fill"
                        )
                    }
                    .buttonStyle(.bordered)
                }

        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var captureButton: some View {
        Button {
            coordinator.toggleStartStop()
        } label: {
            Label(startStopLabel, systemImage: startStopIcon)
        }
        .buttonStyle(.borderedProminent)
        .tint(coordinator.captureState == .idle ? .red : .accentColor)
        .disabled(coordinator.captureState == .finalizing)
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
            Text(statusText)
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(statusColor.opacity(0.12))
        .clipShape(Capsule())
    }

    private var levelMeters: some View {
        HStack(spacing: 10) {
            if coordinator.settings.captureMicrophone {
                LevelMeterBar(label: "Mic", level: coordinator.micLevel)
            }
            if coordinator.settings.captureSystemAudio {
                LevelMeterBar(label: "Sys", level: coordinator.systemLevel)
            }
        }
    }

    @ViewBuilder
    private var bannersSection: some View {
        if !coordinator.banners.isEmpty {
            VStack(spacing: 6) {
                ForEach(coordinator.banners) { alert in
                    BannerRow(alert: alert, coordinator: coordinator)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()
        }
    }

    private var contentSplitView: some View {
        HSplitView {
            recordingsListPane
                .frame(minWidth: 200, idealWidth: 232, maxWidth: 270)

            VStack { detailPane }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var recordingsListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Recordings")
                    .font(.title2.weight(.bold))
                Spacer()
                Menu {
                    Button("Import Audio…") { coordinator.importAudioWithPanel() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Library actions")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            TextField("Search recordings", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            Divider()
            if coordinator.recordings.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No Recordings Yet")
                        .font(.headline)
                    Text("Start recording or drop an audio file here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(coordinator.recordings.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }, selection: $coordinator.selectedRecordingID) { record in
                    RecordingListRow(
                        record: record,
                        jobState: coordinator.transcriptionStates[record.id] ?? .idle
                    )
                    .tag(record.id)
                }
                .listStyle(.inset)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selected = coordinator.selectedRecording {
            RecordingDetailView(
                record: selected,
                coordinator: coordinator,
                playback: coordinator.playback,
                recordButton: AnyView(captureButton)
            )
        } else {
            ContentUnavailableView(
                "Select a Recording",
                systemImage: "waveform.circle",
                description: Text("Choose a recording from the list or import an audio file.")
            )
            if coordinator.captureState == .idle { captureButton.padding() }
        }
    }

    private var startStopLabel: String {
        switch coordinator.captureState {
        case .idle: return "Record"
        case .recording, .paused: return "Stop"
        case .finalizing: return "Saving..."
        }
    }

    private var startStopIcon: String {
        switch coordinator.captureState {
        case .idle: return "record.circle"
        case .recording, .paused: return "stop.fill"
        case .finalizing: return "hourglass"
        }
    }

    private var statusText: String {
        switch coordinator.captureState {
        case .idle: return "Idle"
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .finalizing: return "Finalizing"
        }
    }

    private var statusColor: Color {
        switch coordinator.captureState {
        case .idle: return .secondary
        case .recording: return .red
        case .paused: return .orange
        case .finalizing: return .blue
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    return
                }
                Task { @MainActor in
                    coordinator.importAudioFiles(urls: [url])
                }
            }
        }
        return accepted
    }
}

private struct RecordingListRow: View {
    let record: RecordingRecord
    let jobState: TranscriptionJobState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if case .transcribing(let progress) = jobState {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.blue)
                } else if jobState == .deferredForRecording {
                    Image(systemName: "pause.circle")
                        .foregroundStyle(.orange)
                } else if record.transcriptPath != nil {
                    Image(systemName: "text.alignleft")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if record.status == .finalizationFailed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else if record.diagnostics.hasIssues {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 8) {
                Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text(TimeFormatter.formatShort(record.durationSeconds))
                    .font(.system(.caption, design: .monospaced))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct LevelMeterBar: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule()
                        .fill(level > 0.85 ? Color.red : Color.green)
                        .frame(width: max(2, geo.size.width * CGFloat(max(0, min(1, level)))))
                }
            }
            .frame(width: 48, height: 6)
        }
    }
}

private struct BannerRow: View {
    let alert: ActiveBannerAlert
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(tintColor)
            Text(alert.message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            if let pane = alert.opensSettingsPane {
                Button("Open Settings") {
                    coordinator.openSystemSettings(pane: pane)
                }
                .controlSize(.small)
            }
            Button {
                coordinator.dismissBanner(id: alert.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .help("Dismiss notification")
            .accessibilityLabel("Dismiss notification")
        }
        .padding(8)
        .background(tintColor.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var iconName: String {
        switch alert.severity {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var tintColor: Color {
        switch alert.severity {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}
