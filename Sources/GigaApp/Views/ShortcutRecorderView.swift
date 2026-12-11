import AppKit
import SwiftUI

import GigaCore

public struct ShortcutRecorderView: View {
    public let title: String
    @Binding public var binding: HotkeyBinding
    public let defaultBinding: HotkeyBinding
    public let conflictingBinding: HotkeyBinding
    public let status: ShortcutRegistrationStatus
    public let onCaptureActiveChanged: (Bool) -> Void
    public let onCommit: (HotkeyBinding) -> Void

    @State private var isCapturing = false
    @State private var validationError: String?

    public init(
        title: String,
        binding: Binding<HotkeyBinding>,
        defaultBinding: HotkeyBinding,
        conflictingBinding: HotkeyBinding,
        status: ShortcutRegistrationStatus = .active,
        onCaptureActiveChanged: @escaping (Bool) -> Void = { _ in },
        onCommit: @escaping (HotkeyBinding) -> Void
    ) {
        self.title = title
        self._binding = binding
        self.defaultBinding = defaultBinding
        self.conflictingBinding = conflictingBinding
        self.status = status
        self.onCaptureActiveChanged = onCaptureActiveChanged
        self.onCommit = onCommit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                KeyCaptureButton(
                    displayText: isCapturing ? "Press shortcut..." : binding.displayString,
                    isCapturing: $isCapturing,
                    onCaptureStateChanged: { capturing in
                        onCaptureActiveChanged(capturing)
                    },
                    onInvalidCombo: { message in
                        validationError = message
                    },
                    onCaptured: { captured in
                        if captured.matchesKeyCombo(of: conflictingBinding) {
                            validationError = "Shortcut conflicts with another Giga shortcut."
                        } else {
                            validationError = nil
                            binding = captured
                            onCommit(captured)
                        }
                    }
                )
                .frame(width: 150, height: 26)

                Button("Reset") {
                    if !defaultBinding.matchesKeyCombo(of: conflictingBinding) {
                        validationError = nil
                        binding = defaultBinding
                        onCommit(defaultBinding)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                statusCaption
            }
        }
    }

    @ViewBuilder
    private var statusCaption: some View {
        switch status {
        case .active:
            Text("Global shortcut active")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .disabled:
            Text("Global shortcut disabled")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

private struct KeyCaptureButton: NSViewRepresentable {
    let displayText: String
    @Binding var isCapturing: Bool
    let onCaptureStateChanged: (Bool) -> Void
    let onInvalidCombo: (String) -> Void
    let onCaptured: (HotkeyBinding) -> Void

    func makeNSView(context: Context) -> KeyCaptureNSButton {
        let button = KeyCaptureNSButton()
        button.bezelStyle = .rounded
        syncCallbacks(button)
        return button
    }

    func updateNSView(_ nsView: KeyCaptureNSButton, context: Context) {
        nsView.title = displayText
        nsView.isCapturing = isCapturing
        syncCallbacks(nsView)
    }

    private func syncCallbacks(_ button: KeyCaptureNSButton) {
        button.onCaptureStateChanged = { capturing in
            isCapturing = capturing
            onCaptureStateChanged(capturing)
        }
        button.onInvalidCombo = onInvalidCombo
        button.onKeyCaptured = onCaptured
    }
}

private final class KeyCaptureNSButton: NSButton {
    private static let functionKeyCodes: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
    ]

    var isCapturing = false
    var onCaptureStateChanged: ((Bool) -> Void)?
    var onInvalidCombo: ((String) -> Void)?
    var onKeyCaptured: ((HotkeyBinding) -> Void)?
    nonisolated(unsafe) private var monitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(toggleCapture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopMonitoring()
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    @objc private func toggleCapture() {
        if isCapturing {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    private func startMonitoring() {
        stopMonitoring()
        isCapturing = true
        onCaptureStateChanged?(true)

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Esc cancels recording
                self.stopMonitoring()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            let isFunctionKey = Self.functionKeyCodes.contains(event.keyCode)
            let hasControlOrCommand = flags.contains(.control) || flags.contains(.command)
            guard !flags.isEmpty, hasControlOrCommand || isFunctionKey else {
                NSSound.beep()
                self.onInvalidCombo?("Include ⌘ or ⌃ for global shortcuts (or use F1–F12).")
                return nil
            }
            let carbonMods = GlobalShortcutManager.carbonModifiers(from: flags)
            let display = GlobalShortcutManager.displayString(keyCode: event.keyCode, modifiers: flags)
            let captured = HotkeyBinding(
                keyCode: UInt32(event.keyCode),
                modifiers: carbonMods,
                displayString: display
            )
            self.stopMonitoring()
            self.onKeyCaptured?(captured)
            return nil
        }
    }

    private func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if isCapturing {
            isCapturing = false
            onCaptureStateChanged?(false)
        }
    }
}
