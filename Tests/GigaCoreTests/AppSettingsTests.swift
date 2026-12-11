import Foundation
import XCTest

@testable import GigaCore

final class AppSettingsTests: XCTestCase {
    func testSaveLoadAndDuplicateShortcutRejection() throws {
        let suiteName = "com.giga.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults, storageKey: "settings")
        XCTAssertEqual(store.load(), .default)

        var custom = AppSettings.default
        custom.isRecordingUtilityEnabled = false
        custom.captureSystemAudio = false
        custom.startStopShortcut = HotkeyBinding(keyCode: 12, modifiers: 0x1000 | 0x0800, displayString: "⌃⌥Q")
        try store.save(custom)
        XCTAssertEqual(store.load(), custom)

        custom.pauseResumeShortcut = custom.startStopShortcut
        XCTAssertThrowsError(try store.save(custom)) { error in
            XCTAssertEqual(error as? SettingsValidationError, .duplicateShortcuts)
        }
    }
}
