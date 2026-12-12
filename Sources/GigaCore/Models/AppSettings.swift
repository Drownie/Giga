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
    public static let defaultWhisperModelID = "large-v3-turbo-q8_0"

    public var isRecordingUtilityEnabled: Bool
    public var startStopShortcut: HotkeyBinding
    public var pauseResumeShortcut: HotkeyBinding
    public var captureMicrophone: Bool
    public var captureSystemAudio: Bool
    public var preferredMicrophoneUID: String?
    public var selectedWhisperModelID: String
    public var transcriptionLanguageMode: TranscriptionLanguageMode
    public var transcriptionStrategy: TranscriptionStrategy

    public static let `default` = AppSettings(
        isRecordingUtilityEnabled: true,
        startStopShortcut: .defaultStartStop,
        pauseResumeShortcut: .defaultPauseResume,
        captureMicrophone: true,
        captureSystemAudio: true,
        preferredMicrophoneUID: nil,
        selectedWhisperModelID: defaultWhisperModelID,
        transcriptionLanguageMode: .auto,
        transcriptionStrategy: .defaultStrategy
    )

    public init(
        isRecordingUtilityEnabled: Bool = true,
        startStopShortcut: HotkeyBinding = .defaultStartStop,
        pauseResumeShortcut: HotkeyBinding = .defaultPauseResume,
        captureMicrophone: Bool = true,
        captureSystemAudio: Bool = true,
        preferredMicrophoneUID: String? = nil,
        selectedWhisperModelID: String = AppSettings.defaultWhisperModelID,
        transcriptionLanguageMode: TranscriptionLanguageMode = .auto,
        transcriptionStrategy: TranscriptionStrategy = .defaultStrategy
    ) {
        self.isRecordingUtilityEnabled = isRecordingUtilityEnabled
        self.startStopShortcut = startStopShortcut
        self.pauseResumeShortcut = pauseResumeShortcut
        self.captureMicrophone = captureMicrophone
        self.captureSystemAudio = captureSystemAudio
        self.preferredMicrophoneUID = preferredMicrophoneUID
        self.selectedWhisperModelID = selectedWhisperModelID
        self.transcriptionLanguageMode = transcriptionLanguageMode
        self.transcriptionStrategy = transcriptionStrategy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isRecordingUtilityEnabled = try container.decodeIfPresent(Bool.self, forKey: .isRecordingUtilityEnabled) ?? true
        self.startStopShortcut = try container.decodeIfPresent(HotkeyBinding.self, forKey: .startStopShortcut) ?? .defaultStartStop
        self.pauseResumeShortcut = try container.decodeIfPresent(HotkeyBinding.self, forKey: .pauseResumeShortcut) ?? .defaultPauseResume
        self.captureMicrophone = try container.decodeIfPresent(Bool.self, forKey: .captureMicrophone) ?? true
        self.captureSystemAudio = try container.decodeIfPresent(Bool.self, forKey: .captureSystemAudio) ?? true
        self.preferredMicrophoneUID = try container.decodeIfPresent(String.self, forKey: .preferredMicrophoneUID)
        self.selectedWhisperModelID = try container.decodeIfPresent(String.self, forKey: .selectedWhisperModelID) ?? Self.defaultWhisperModelID
        self.transcriptionLanguageMode = try container.decodeIfPresent(TranscriptionLanguageMode.self, forKey: .transcriptionLanguageMode) ?? .auto
        self.transcriptionStrategy = try container.decodeIfPresent(TranscriptionStrategy.self, forKey: .transcriptionStrategy) ?? .defaultStrategy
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
