import AppKit
import SwiftUI

import GigaCore

@MainActor
@main
public final class GigaAppMain: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var coordinator: AppCoordinator?
    private var menuBarController: MenuBarController?
    private var mainWindow: NSWindow?

    public static func main() {
        let app = NSApplication.shared
        let delegate = GigaAppMain()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppCoordinator()
        self.coordinator = coordinator

        coordinator.setOpenWindowHandler { [weak self] in
            self?.openMainWindow()
        }

        self.menuBarController = MenuBarController(coordinator: coordinator)
        openMainWindow()
    }

    public nonisolated func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow()
        }
        return true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator else { return .terminateNow }

        switch coordinator.captureState {
        case .idle:
            return .terminateNow

        case .recording, .paused:
            let elapsed = TimeFormatter.formatHMS(coordinator.elapsedSeconds)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Recording in Progress"
            alert.informativeText = "Giga is currently \(coordinator.captureState.rawValue) (\(elapsed) elapsed). Stop and save this recording before quitting?"
            alert.addButton(withTitle: "Stop, Save & Quit")
            alert.addButton(withTitle: "Cancel")

            openMainWindow()
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else {
                return .terminateCancel
            }

            Task { @MainActor in
                _ = await coordinator.stopRecording()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater

        case .finalizing:
            Task { @MainActor in
                while coordinator.captureState == .finalizing {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing == mainWindow else {
            return
        }
        mainWindow = nil
        NSApp.setActivationPolicy(.accessory)
        coordinator?.reapplyShortcuts()
    }

    private func openMainWindow() {
        guard let coordinator else { return }
        NSApp.setActivationPolicy(.regular)
        coordinator.reapplyShortcuts()

        if let existing = mainWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = MainWindowView(coordinator: coordinator)
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Giga"
        window.setContentSize(NSSize(width: 980, height: 640))
        window.minSize = NSSize(width: 880, height: 560)
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable])
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)

        mainWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }
}
