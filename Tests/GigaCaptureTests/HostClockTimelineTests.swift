import XCTest

@testable import GigaCapture

final class HostClockTimelineTests: XCTestCase {
    func testTimelineExcludesPausedIntervalsAcrossMultipleCycles() {
        let start: UInt64 = 1_000_000_000
        let timeline = RecordingTimeline(startHostTime: start)

        let t1 = start + HostClock.ticks(forSeconds: 2.5)
        XCTAssertEqual(timeline.effectiveSeconds(at: t1), 2.5, accuracy: 0.005)

        timeline.pause(at: t1)
        let duringPause = t1 + HostClock.ticks(forSeconds: 10.0)
        XCTAssertEqual(timeline.effectiveSeconds(at: duringPause), 2.5, accuracy: 0.005)

        timeline.resume(at: duringPause)
        let afterResume = duringPause + HostClock.ticks(forSeconds: 1.5)
        XCTAssertEqual(timeline.effectiveSeconds(at: afterResume), 4.0, accuracy: 0.005)
        XCTAssertEqual(timeline.accumulatedPausedSeconds, 10.0, accuracy: 0.005)
    }
}
