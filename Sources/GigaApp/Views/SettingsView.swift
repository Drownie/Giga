import SwiftUI

import GigaCapture
import GigaCore
import GigaTranscription

public struct SettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Form {
            Section("Recording Utility & Global Shortcuts") {
                Toggle(
                    "Enable Recording Utility Global Shortcuts",
                    isOn: Binding(
                        get: { coordinator.settings.isRecordingUtilityEnabled },
                        set: { coordinator.setRecordingUtilityEnabled($0) }
                    )
                )

                ShortcutRecorderView(
                    title: "Start / Stop Recording",
                    binding: Binding(
                        get: { coordinator.settings.startStopShortcut },
                        set: { newBinding in
                            var updated = coordinator.settings
                            updated.startStopShortcut = newBinding
                            coordinator.updateSettings(updated)
                        }
                    ),
                    defaultBinding: .defaultStartStop,
                    conflictingBinding: coordinator.settings.pauseResumeShortcut,
                    status: coordinator.startStopShortcutStatus,
                    onCaptureActiveChanged: { coordinator.setShortcutsSuspended($0) },
                    onCommit: { _ in }
                )
                .disabled(!coordinator.settings.isRecordingUtilityEnabled)

                ShortcutRecorderView(
                    title: "Pause / Resume Recording",
                    binding: Binding(
                        get: { coordinator.settings.pauseResumeShortcut },
                        set: { newBinding in
                            var updated = coordinator.settings
                            updated.pauseResumeShortcut = newBinding
                            coordinator.updateSettings(updated)
                        }
                    ),
                    defaultBinding: .defaultPauseResume,
                    conflictingBinding: coordinator.settings.startStopShortcut,
                    status: coordinator.pauseResumeShortcutStatus,
                    onCaptureActiveChanged: { coordinator.setShortcutsSuspended($0) },
                    onCommit: { _ in }
                )
                .disabled(!coordinator.settings.isRecordingUtilityEnabled)
            }

            Section("Audio Sources (48 kHz Dual Track)") {
                Toggle(
                    "Capture Microphone",
                    isOn: Binding(
                        get: { coordinator.settings.captureMicrophone },
                        set: { value in
                            var updated = coordinator.settings
                            updated.captureMicrophone = value
                            coordinator.updateSettings(updated)
                        }
                    )
                )

                Picker(
                    "Microphone Input Device",
                    selection: Binding(
                        get: { coordinator.settings.preferredMicrophoneUID ?? "" },
                        set: { uid in
                            var updated = coordinator.settings
                            updated.preferredMicrophoneUID = uid.isEmpty ? nil : uid
                            coordinator.updateSettings(updated)
                        }
                    )
                ) {
                    Text("System Default").tag("")
                    ForEach(coordinator.availableInputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .disabled(!coordinator.settings.captureMicrophone)

                Toggle(
                    "Capture System Audio (Core Audio Process Tap)",
                    isOn: Binding(
                        get: { coordinator.settings.captureSystemAudio },
                        set: { value in
                            var updated = coordinator.settings
                            updated.captureSystemAudio = value
                            coordinator.updateSettings(updated)
                        }
                    )
                )
            }

            Section("Permissions & Storage") {
                HStack {
                    Text("Microphone Permission")
                    Spacer()
                    Text(coordinator.microphonePermission.rawValue.capitalized)
                        .foregroundStyle(.secondary)
                    Button("Open Privacy Settings") {
                        coordinator.openSystemSettings(pane: .microphone)
                    }
                }

                HStack {
                    Text("System Audio Recording Permission")
                    Spacer()
                    Button("Open Privacy Settings") {
                        coordinator.openSystemSettings(pane: .systemAudio)
                    }
                }

                HStack {
                    Text("Recordings Folder")
                    Spacer()
                    Button("Reveal in Finder") {
                        coordinator.revealRecordingsFolder()
                    }
                }
            }

            Section("Offline Transcription (Whisper.cpp Metal)") {
                Picker(
                    "Default Language Mode",
                    selection: Binding(
                        get: { coordinator.settings.transcriptionLanguageMode },
                        set: { value in
                            var updated = coordinator.settings
                            updated.transcriptionLanguageMode = value
                            coordinator.updateSettings(updated)
                        }
                    )
                ) {
                    ForEach(TranscriptionLanguageMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker(
                    "Mixed-Language Strategy",
                    selection: Binding(
                        get: { coordinator.settings.transcriptionStrategy },
                        set: { value in
                            var updated = coordinator.settings
                            updated.transcriptionStrategy = value
                            coordinator.updateSettings(updated)
                        }
                    )
                ) {
                    ForEach(TranscriptionStrategy.allCases) { strat in
                        Text(strat.displayName).tag(strat)
                    }
                }

                Picker(
                    "Active Whisper Model",
                    selection: Binding(
                        get: { coordinator.settings.selectedWhisperModelID },
                        set: { value in
                            var updated = coordinator.settings
                            updated.selectedWhisperModelID = value
                            coordinator.updateSettings(updated)
                        }
                    )
                ) {
                    ForEach(ModelCatalog.whisperModels) { spec in
                        Text(spec.displayName).tag(spec.id)
                    }
                }

                ForEach(ModelCatalog.allModels) { spec in
                    ModelRowView(spec: spec, coordinator: coordinator)
                }

                HStack {
                    Text("Models Folder")
                    Spacer()
                    Button("Reveal in Finder") {
                        coordinator.revealModelsFolder()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            coordinator.refreshEnvironmentState()
            coordinator.refreshInstalledModels()
        }
    }
}

private struct ModelRowView: View {
    let spec: WhisperModelSpec
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(spec.displayName)
                        .font(.subheadline.weight(.medium))
                    Text("\(spec.summary) (\(TimeFormatter.formatByteCount(spec.expectedBytes)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let progress = coordinator.modelDownloadProgress[spec.id] {
                    ProgressView(value: progress, total: 1.0)
                        .frame(width: 90)
                    Button("Cancel") {
                        coordinator.cancelModelDownload(spec)
                    }
                    .controlSize(.small)
                } else if coordinator.installedModelIDs.contains(spec.id) {
                    Text("Installed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                    Button("Delete", role: .destructive) {
                        coordinator.deleteModel(spec)
                    }
                    .controlSize(.small)
                } else {
                    Button("Download") {
                        coordinator.downloadModel(spec)
                    }
                    .controlSize(.small)
                }
            }

            if let err = coordinator.modelErrors[spec.id] {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }
}
