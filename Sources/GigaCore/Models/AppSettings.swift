import Foundation

public struct HotkeyBinding: Codable, Sendable, Equatable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var displayString: String

    // Carbon virtual key codes + Carbon modifier bitmasks (controlKey=0x1000, optionKey=0x0800).
    public static let defaultStartStop = HotkeyBinding(
        keyCode: 15, // 'R'
        modifiers: 0x1000 | 0x0800,
        displayString: "⌃⌥R"
    )

    public static let defaultPauseResume = HotkeyBinding(
        keyCode: 35, // 'P'
        modifiers: 0x1000 | 0x0800,
        displayString: "⌃⌥P"
    )

    public init(keyCode: UInt32, modifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayString = displayString
    }

    public func matchesKeyCombo(of other: HotkeyBinding) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var isRecordingUtilityEnabled: Bool
    public var startStopShortcut: HotkeyBinding
    public var pauseResumeShortcut: HotkeyBinding
    public var captureMicrophone: Bool
    public var captureSystemAudio: Bool
    public var preferredMicrophoneUID: String?

    public static let `default` = AppSettings(
        isRecordingUtilityEnabled: true,
        startStopShortcut: .defaultStartStop,
        pauseResumeShortcut: .defaultPauseResume,
        captureMicrophone: true,
        captureSystemAudio: true,
        preferredMicrophoneUID: nil
    )

    public init(
        isRecordingUtilityEnabled: Bool = true,
        startStopShortcut: HotkeyBinding = .defaultStartStop,
        pauseResumeShortcut: HotkeyBinding = .defaultPauseResume,
        captureMicrophone: Bool = true,
        captureSystemAudio: Bool = true,
        preferredMicrophoneUID: String? = nil
    ) {
        self.isRecordingUtilityEnabled = isRecordingUtilityEnabled
        self.startStopShortcut = startStopShortcut
        self.pauseResumeShortcut = pauseResumeShortcut
        self.captureMicrophone = captureMicrophone
        self.captureSystemAudio = captureSystemAudio
        self.preferredMicrophoneUID = preferredMicrophoneUID
    }
}

public enum SettingsValidationError: LocalizedError, Equatable {
    case duplicateShortcuts

    public var errorDescription: String? {
        switch self {
        case .duplicateShortcuts:
            return "Start/Stop and Pause/Resume global shortcuts must be different."
        }
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "com.giga.app.settings.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save(_ settings: AppSettings) throws {
        if settings.startStopShortcut.matchesKeyCombo(of: settings.pauseResumeShortcut) {
            throw SettingsValidationError.duplicateShortcuts
        }
        let data = try JSONEncoder().encode(settings)
        defaults.set(data, forKey: storageKey)
    }
}
