import Foundation
import XCTest

@testable import GigaCore

final class DiskSpaceMonitorTests: XCTestCase {
    private let probeURL = URL(fileURLWithPath: "/tmp")

    func testPreStartThresholds() throws {
        let criticalMonitor = DiskSpaceMonitor { _ in 400 * 1_048_576 }
        if case .critical = try criticalMonitor.checkBeforeStart(at: probeURL) {
        } else {
            XCTFail("Expected critical below 500 MB")
        }

        let warningMonitor = DiskSpaceMonitor { _ in 2_000 * 1_048_576 }
        if case .warning = try warningMonitor.checkBeforeStart(at: probeURL) {
        } else {
            XCTFail("Expected warning between 500 MB and 4.5 GB")
        }

        let okMonitor = DiskSpaceMonitor { _ in 10_000 * 1_048_576 }
        if case .ok = try okMonitor.checkBeforeStart(at: probeURL) {
        } else {
            XCTFail("Expected ok at 10 GB")
        }
    }

    func testLiveRecordingThresholds() throws {
        let criticalMonitor = DiskSpaceMonitor { _ in 200 * 1_048_576 }
        if case .critical = try criticalMonitor.checkDuringRecording(at: probeURL) {
        } else {
            XCTFail("Expected critical auto-stop below 250 MB")
        }

        let warningMonitor = DiskSpaceMonitor { _ in 800 * 1_048_576 }
        if case .warning = try warningMonitor.checkDuringRecording(at: probeURL) {
        } else {
            XCTFail("Expected warning below 1 GB")
        }

        let okMonitor = DiskSpaceMonitor { _ in 2_000 * 1_048_576 }
        if case .ok = try okMonitor.checkDuringRecording(at: probeURL) {
        } else {
            XCTFail("Expected ok above 1 GB")
        }
    }
}
