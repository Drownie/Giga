import AVFoundation
import Foundation

public enum AudioPermissions {
    public enum Status: String, Sendable {
        case authorized
        case denied
        case notDetermined
        case unknown
    }

    public enum SettingsPane: String, Sendable {
        case microphone = "Privacy_Microphone"
        case systemAudio = "Privacy_AudioCapture"
    }

    public static var microphoneStatus: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .unknown
        }
    }

    @discardableResult
    public static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public static func settingsURL(for pane: SettingsPane) -> URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)")!
    }
}
