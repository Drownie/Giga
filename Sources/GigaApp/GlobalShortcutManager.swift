import AppKit
import Carbon.HIToolbox
import Foundation
import os

import GigaCore

public enum ShortcutRegistrationStatus: Equatable, Sendable {
    case disabled
    case active
    case failed(String)
}

@MainActor
public final class GlobalShortcutManager {
    public var onStartStopTriggered: (() -> Void)?
    public var onPauseResumeTriggered: (() -> Void)?

    fileprivate nonisolated static let signature: OSType = 0x4749_4741 // 'GIGA'
    private static let startStopID: UInt32 = 1
    private static let pauseResumeID: UInt32 = 2
    private static let logger = Logger(subsystem: "com.giga.app", category: "shortcuts")

    private let storage = HotKeyStorage()
    private var installStatus: OSStatus = noErr
    private var isSuspended = false

    public init() {
        installEventHandler()
    }

    @discardableResult
    public func apply(settings: AppSettings) -> (startStop: ShortcutRegistrationStatus, pauseResume: ShortcutRegistrationStatus) {
        storage.unregisterHotKeys()

        guard settings.isRecordingUtilityEnabled, !isSuspended else {
            Self.logger.info("Global shortcuts disabled (enabled=\(settings.isRecordingUtilityEnabled), suspended=\(self.isSuspended))")
            return (.disabled, .disabled)
        }

        if installStatus != noErr {
            let reason = "Carbon shortcut handler unavailable (OSStatus \(installStatus))."
            Self.logger.error("\(reason, privacy: .public)")
            return (.failed(reason), .failed(reason))
        }

        let startStatus = register(
            binding: settings.startStopShortcut,
            id: Self.startStopID,
            assign: { storage.startStopHotKeyRef = $0 }
        )
        let pauseStatus = register(
            binding: settings.pauseResumeShortcut,
            id: Self.pauseResumeID,
            assign: { storage.pauseResumeHotKeyRef = $0 }
        )
        return (startStatus, pauseStatus)
    }

    @discardableResult
    public func setSuspended(_ suspended: Bool, settings: AppSettings) -> (startStop: ShortcutRegistrationStatus, pauseResume: ShortcutRegistrationStatus) {
        isSuspended = suspended
        return apply(settings: settings)
    }

    private func register(
        binding: HotkeyBinding,
        id: UInt32,
        assign: (EventHotKeyRef) -> Void
    ) -> ShortcutRegistrationStatus {
        guard let target = GetEventDispatcherTarget() else {
            return .failed("System event dispatcher unavailable.")
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotKeyID,
            target,
            0,
            &newRef
        )
        if status == noErr, let newRef {
            assign(newRef)
            Self.logger.info("Registered global shortcut \(binding.displayString, privacy: .public) (id=\(id))")
            return .active
        }

        let reason = Self.describeRegistrationFailure(status: status, binding: binding)
        Self.logger.error("Failed to register shortcut \(binding.displayString, privacy: .public) (id=\(id), status=\(status))")
        return .failed(reason)
    }

    private func installEventHandler() {
        guard let target = GetEventDispatcherTarget() else {
            installStatus = OSStatus(paramErr)
            Self.logger.error("GetEventDispatcherTarget() returned nil")
            return
        }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = InstallEventHandler(
            target,
            gigaHotKeyCallback,
            1,
            &eventSpec,
            userData,
            &ref
        )
        installStatus = status
        storage.handlerRef = ref
        if status != noErr {
            Self.logger.error("InstallEventHandler failed (status=\(status))")
        }
    }

    fileprivate func handleHotKey(id: UInt32) {
        Self.logger.info("Triggered global shortcut id=\(id)")
        switch id {
        case Self.startStopID:
            onStartStopTriggered?()
        case Self.pauseResumeID:
            onPauseResumeTriggered?()
        default:
            break
        }
    }

    private static func describeRegistrationFailure(status: OSStatus, binding: HotkeyBinding) -> String {
        if status == OSStatus(eventHotKeyExistsErr) {
            return "Shortcut \(binding.displayString) is already claimed by another app or system shortcut."
        }
        if status == -9868 {
            return "Shortcut \(binding.displayString) was blocked by macOS; include ⌘ or ⌃."
        }
        return "Shortcut \(binding.displayString) failed to register (OSStatus \(status))."
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    public static func displayString(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> String {
        var parts = ""
        if modifiers.contains(.control) { parts += "⌃" }
        if modifiers.contains(.option) { parts += "⌥" }
        if modifiers.contains(.shift) { parts += "⇧" }
        if modifiers.contains(.command) { parts += "⌘" }
        parts += keyLabel(for: keyCode)
        return parts
    }

    private static func keyLabel(for keyCode: UInt16) -> String {
        let mapping: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
            20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
            29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
            40: "K", 45: "N", 46: "M", 49: "Space", 36: "Return", 53: "Esc",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return mapping[keyCode] ?? "Key\(keyCode)"
    }
}

private final class HotKeyStorage: @unchecked Sendable {
    var handlerRef: EventHandlerRef?
    var startStopHotKeyRef: EventHotKeyRef?
    var pauseResumeHotKeyRef: EventHotKeyRef?

    deinit {
        unregisterHotKeys()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    func unregisterHotKeys() {
        if let ref = startStopHotKeyRef {
            UnregisterEventHotKey(ref)
            startStopHotKeyRef = nil
        }
        if let ref = pauseResumeHotKeyRef {
            UnregisterEventHotKey(ref)
            pauseResumeHotKeyRef = nil
        }
    }
}

private func gigaHotKeyCallback(
    _: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    guard hotKeyID.signature == GlobalShortcutManager.signature else {
        return OSStatus(eventNotHandledErr)
    }

    let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
    let id = hotKeyID.id
    DispatchQueue.main.async {
        manager.handleHotKey(id: id)
    }
    return noErr
}
