import AppKit
import Combine
import Foundation

import GigaCapture
import GigaCore

@MainActor
public final class MenuBarController: NSObject {
    private let coordinator: AppCoordinator
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var cancellables: Set<AnyCancellable> = []

    private let statusMenuItem = NSMenuItem(title: "Status: Idle", action: nil, keyEquivalent: "")
    private let warningMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let startStopMenuItem = NSMenuItem(title: "Start Recording", action: #selector(handleStartStop), keyEquivalent: "")
    private let pauseResumeMenuItem = NSMenuItem(title: "Pause Recording", action: #selector(handlePauseResume), keyEquivalent: "")
    private let utilityEnabledMenuItem = NSMenuItem(title: "Recording Utility Enabled", action: #selector(handleToggleUtility), keyEquivalent: "")
    private let openGigaMenuItem = NSMenuItem(title: "Open Giga", action: #selector(handleOpenGiga), keyEquivalent: "")
    private let quitMenuItem = NSMenuItem(title: "Quit Giga", action: #selector(handleQuit), keyEquivalent: "q")

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configureMenu()
        observeCoordinator()
        refreshUI()
    }

    private func configureMenu() {
        statusMenuItem.isEnabled = false
        warningMenuItem.isEnabled = false
        warningMenuItem.isHidden = true

        startStopMenuItem.target = self
        pauseResumeMenuItem.target = self
        utilityEnabledMenuItem.target = self
        openGigaMenuItem.target = self
        quitMenuItem.target = self

        menu.addItem(statusMenuItem)
        menu.addItem(warningMenuItem)
        menu.addItem(.separator())
        menu.addItem(startStopMenuItem)
        menu.addItem(pauseResumeMenuItem)
        menu.addItem(.separator())
        menu.addItem(utilityEnabledMenuItem)
        menu.addItem(.separator())
        menu.addItem(openGigaMenuItem)
        menu.addItem(.separator())
        menu.addItem(quitMenuItem)

        statusItem.menu = menu
    }

    private func observeCoordinator() {
        coordinator.$captureState
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)

        coordinator.$elapsedSeconds
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)

        coordinator.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)

        coordinator.$banners
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)

        coordinator.$startStopShortcutStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)

        coordinator.$pauseResumeShortcutStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshUI() }
            .store(in: &cancellables)
    }

    private func refreshUI() {
        updateStatusButton()
        updateMenuItems()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let formatted = TimeFormatter.formatHMS(coordinator.elapsedSeconds)

        switch coordinator.captureState {
        case .idle:
            let hasAlert = coordinator.banners.contains { $0.severity != .info }
            if hasAlert {
                button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Giga Warning")
                button.image?.isTemplate = false
                button.contentTintColor = .systemOrange
            } else {
                button.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "Giga")
                button.image?.isTemplate = true
                button.contentTintColor = nil
            }
            button.title = ""
        case .recording:
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
            button.contentTintColor = .systemRed
            button.title = " \(formatted)"
        case .paused:
            button.image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: "Paused")
            button.contentTintColor = .systemOrange
            button.title = " \(formatted)"
        case .finalizing:
            button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Saving")
            button.contentTintColor = .labelColor
            button.title = " Saving..."
        }
    }

    private func updateMenuItems() {
        let elapsedText = TimeFormatter.formatHMS(coordinator.elapsedSeconds)
        let startHotkey = coordinator.settings.isRecordingUtilityEnabled
            ? " (\(coordinator.settings.startStopShortcut.displayString))"
            : ""
        let pauseHotkey = coordinator.settings.isRecordingUtilityEnabled
            ? " (\(coordinator.settings.pauseResumeShortcut.displayString))"
            : ""

        switch coordinator.captureState {
        case .idle:
            statusMenuItem.title = "Status: Idle"
            startStopMenuItem.title = "Start Recording\(startHotkey)"
            startStopMenuItem.isEnabled = true
            pauseResumeMenuItem.title = "Pause Recording\(pauseHotkey)"
            pauseResumeMenuItem.isEnabled = false
        case .recording:
            statusMenuItem.title = "Status: Recording (\(elapsedText))"
            startStopMenuItem.title = "Stop Recording\(startHotkey)"
            startStopMenuItem.isEnabled = true
            pauseResumeMenuItem.title = "Pause Recording\(pauseHotkey)"
            pauseResumeMenuItem.isEnabled = true
        case .paused:
            statusMenuItem.title = "Status: Paused (\(elapsedText))"
            startStopMenuItem.title = "Stop Recording\(startHotkey)"
            startStopMenuItem.isEnabled = true
            pauseResumeMenuItem.title = "Resume Recording\(pauseHotkey)"
            pauseResumeMenuItem.isEnabled = true
        case .finalizing:
            statusMenuItem.title = "Status: Saving Recording..."
            startStopMenuItem.title = "Stop Recording"
            startStopMenuItem.isEnabled = false
            pauseResumeMenuItem.title = "Pause Recording"
            pauseResumeMenuItem.isEnabled = false
        }

        utilityEnabledMenuItem.state = coordinator.settings.isRecordingUtilityEnabled ? .on : .off

        if let firstWarning = coordinator.banners.first(where: { $0.severity != .info }) {
            warningMenuItem.title = "⚠︎ \(firstWarning.message)"
            warningMenuItem.isHidden = false
        } else {
            warningMenuItem.isHidden = true
        }
    }

    @objc private func handleStartStop() {
        coordinator.toggleStartStop()
    }

    @objc private func handlePauseResume() {
        coordinator.togglePauseResume()
    }

    @objc private func handleToggleUtility() {
        coordinator.setRecordingUtilityEnabled(!coordinator.settings.isRecordingUtilityEnabled)
    }

    @objc private func handleOpenGiga() {
        coordinator.openMainWindowToRecordingTab()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
