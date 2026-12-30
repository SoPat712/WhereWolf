import CoreLocation
import XCTest
@testable import WhereWolf

@MainActor
final class BarometerTests: XCTestCase {
    func testPointsTakeTheNearestReadingWithinThirtySeconds() {
        let barometer = Barometer()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        barometer.record(pressure: 101.32549, date: start)
        barometer.record(pressure: 99, date: start.addingTimeInterval(1))  // Too soon after the first.
        barometer.record(pressure: 100.5, date: start.addingTimeInterval(20))
        barometer.record(altitude: 12.34, accuracy: 1.26, date: start.addingTimeInterval(20))
        XCTAssertEqual(barometer.properties(for: start.addingTimeInterval(4))["pressure"], 101.325)
        let near = barometer.properties(for: start.addingTimeInterval(25))
        XCTAssertEqual(near["pressure"], 100.5)
        XCTAssertEqual(near["absolute_altitude"], 12.3)
        XCTAssertEqual(near["absolute_altitude_accuracy"], 1.3)
        XCTAssertTrue(barometer.properties(for: start.addingTimeInterval(51)).isEmpty)
        XCTAssertTrue(barometer.properties(for: start.addingTimeInterval(-31)).isEmpty)
        XCTAssertTrue(barometer.properties(for: nil).isEmpty)
    }

    func testImpossibleReadingsAreIgnored() {
        let barometer = Barometer()
        let now = Date()
        barometer.record(pressure: .nan, date: now)
        barometer.record(pressure: 0, date: now)
        barometer.record(altitude: .infinity, accuracy: 1, date: now)
        XCTAssertTrue(barometer.properties(for: now).isEmpty)
    }

    func testPressureGoesWithPointsOnlyWhenTurnedOnAndReachesOwnTracks() throws {
        let manager = GLManager.shared()!
        let saved = manager.includeAirPressure
        defer { manager.includeAirPressure = saved }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        Barometer.shared.record(pressure: 98.765, date: date)
        let location = CLLocation(coordinate: .init(latitude: 45, longitude: -122), altitude: 0, horizontalAccuracy: 5,
                                  verticalAccuracy: 5, timestamp: date)
        func record() throws -> [String: Any] {
            let result = manager.perform(NSSelectorFromString("currentDictionaryFromLocation:"), with: location)
            return try XCTUnwrap(result?.takeUnretainedValue() as? [String: Any])
        }
        manager.includeAirPressure = false
        XCTAssertNil((try record()["properties"] as? [String: Any])?["pressure"])
        manager.includeAirPressure = true
        let point = try record()
        XCTAssertEqual((point["properties"] as? [String: Any])?["pressure"] as? Double, 98.765)
        let sent = manager.perform(NSSelectorFromString("owntracksRecordFromQueuedRecord:"), with: point)?.takeUnretainedValue()
        XCTAssertEqual((sent as? [String: Any])?["p"] as? Double, 98.765)
    }
}
